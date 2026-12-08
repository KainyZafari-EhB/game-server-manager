BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function Get-HostScriptKind { param($ScriptBlock) $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() } }
    foreach ($s in @(@{ N = 'mc'; G = 'minecraft-java' }, @{ N = 'ut'; G = 'unturned' })) {
        InModuleScope GameServerManager -Parameters $s {
            Save-GsmServerRecord -Record ([ordered]@{ Name = $N; Game = $G; Host = 'local'; Container = "gsm-$N"; Volume = "gsm-$N-data"; Ports = @(); DesiredState = 'Running' })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Whitelist' {
    BeforeEach {
        $script:Files = @{
            'server.properties' = "motd=hoi`r`nwhite-list=true`r`nenforce-whitelist=false"
            'whitelist.json'    = '[{"uuid":"1","name":"Notch"},{"uuid":"2","name":"Alex"}]'
        }
        $script:Status = 'Running'
        $script:Answer = 'Added x to the whitelist'
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            if ((Get-HostScriptKind $ScriptBlock) -ne 'ReadVolumeFile') { throw 'unexpected' }
            $ArgumentList[0] | Should -Be 'gsm-mc-data'
            $script:Files[$ArgumentList[1]]
        }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = $Name; Status = $script:Status } }
        Mock Send-GameServerCommand -ModuleName GameServerManager -MockWith { $script:Sent.Add($Command); $script:Answer }
    }

    Context 'Reading (works while stopped)' {
        It 'reads on/off from server.properties and the sorted names from whitelist.json' {
            $script:Status = 'Stopped'
            $w = Get-GameServerWhitelist -Name mc
            $w.Enabled | Should -BeTrue
            $w.Players | Should -Be @('Alex', 'Notch')
        }
        It 'reads "off" and an empty list' {
            $script:Files['server.properties'] = 'white-list=false'
            $script:Files['whitelist.json'] = '[]'
            $w = Get-GameServerWhitelist -Name mc
            $w.Enabled | Should -BeFalse
            @($w.Players).Count | Should -Be 0
        }
        It 'gives Enabled $null when the server never started (no files yet)' {
            $script:Files = @{}
            $w = Get-GameServerWhitelist -Name mc
            $w.Enabled | Should -BeNullOrEmpty
            @($w.Players).Count | Should -Be 0
        }
        It 'warns about a broken list file instead of failing' {
            $script:Files['whitelist.json'] = '{kapot'
            $w = Get-GameServerWhitelist -Name mc -WarningVariable warn -WarningAction SilentlyContinue
            $warn | Should -Not -BeNullOrEmpty
            @($w.Players).Count | Should -Be 0
        }
        It 'refuses a game without a whitelist and an unknown server' {
            { Get-GameServerWhitelist -Name ut } | Should -Throw "*'unturned' heeft geen whitelist*"
            { Get-GameServerWhitelist -Name nope } | Should -Throw "*Onbekende server 'nope'*"
        }
    }

    Context 'Changing (through the console)' {
        It 'adds and removes players with the profile commands and logs each one' {
            Add-GameServerWhitelist -Name mc -Player Kainy, Jan_2 | Out-Null
            Remove-GameServerWhitelist -Name mc -Player Jan_2 | Out-Null
            $script:Sent | Should -Be @('whitelist add Kainy', 'whitelist add Jan_2', 'whitelist remove Jan_2')
            @(Get-GsmLog -Server mc | Where-Object action -eq 'WhitelistAdd').Count | Should -Be 2
            @(Get-GsmLog -Server mc | Where-Object action -eq 'WhitelistRemove').Count | Should -Be 1
        }
        It 'turns the whitelist on and off' {
            Set-GameServerWhitelist -Name mc -Enabled $true | Out-Null
            Set-GameServerWhitelist -Name mc -Enabled $false | Out-Null
            $script:Sent | Should -Be @('whitelist on', 'whitelist off')
        }
        It 'refuses invalid names before sending anything (no command injection)' -TestCases @(
            @{ P = 'a b' }, @{ P = 'ab' }, @{ P = ('x' * 17) }, @{ P = 'naam;stop' }, @{ P = "x`nstop" }, @{ P = 'Jan/2' }
        ) {
            { Add-GameServerWhitelist -Name mc -Player $P } | Should -Throw '*Ongeldige spelernaam*'
            { Remove-GameServerWhitelist -Name mc -Player $P } | Should -Throw '*Ongeldige spelernaam*'
            $script:Sent | Should -BeNullOrEmpty
        }
        It 'checks all names first: one bad name sends nothing' {
            { Add-GameServerWhitelist -Name mc -Player Goed, 'niet goed' } | Should -Throw
            $script:Sent | Should -BeNullOrEmpty
        }
        It 'shows the game''s own refusal (e.g. a player that does not exist) and does not log success' {
            $script:Answer = 'That player does not exist'
            { Add-GameServerWhitelist -Name mc -Player Qx9zzNoOneHere7 } | Should -Throw "*weigerde 'whitelist add Qx9zzNoOneHere7': That player does not exist*"
            Get-GsmLog -Server mc | Where-Object message -like '*Qx9zz*' | Should -BeNullOrEmpty
        }
        It 'needs a running server and says how to fix it' {
            $script:Status = 'Stopped'
            { Add-GameServerWhitelist -Name mc -Player Kainy } | Should -Throw '*draait niet. Start hem eerst*'
            $script:Sent | Should -BeNullOrEmpty
        }
        It 'does nothing with -WhatIf' {
            Add-GameServerWhitelist -Name mc -Player Kainy -WhatIf
            Set-GameServerWhitelist -Name mc -Enabled $true -WhatIf
            $script:Sent | Should -BeNullOrEmpty
        }
    }

    Context 'Internal helpers' {
        It 'Get-GsmWhitelistProfile returns the record and the profile part' {
            $i = InModuleScope GameServerManager { Get-GsmWhitelistProfile -Name mc }
            $i.Record.Game | Should -Be 'minecraft-java'
            $i.Whitelist.ListFile | Should -Be 'whitelist.json'
        }
        It 'Invoke-GsmWhitelistCommand returns the trimmed answer' {
            $script:Answer = "  Whitelist is now turned on `n"
            InModuleScope GameServerManager { Invoke-GsmWhitelistCommand -Info (Get-GsmWhitelistProfile -Name mc) -Command 'whitelist on' } |
                Should -Be 'Whitelist is now turned on'
        }
    }
}

Describe 'Minecraft password refusal points to the whitelist' {
    It 'names the cmdlet to use instead' {
        $pw = ConvertTo-SecureString 'Geheim123' -AsPlainText -Force
        { New-GameServer -Name 'mcpw2' -Game 'minecraft-java' -HostName 'local' -Password $pw } | Should -Throw '*Add-GameServerWhitelist -Name mcpw2*'
    }
}
