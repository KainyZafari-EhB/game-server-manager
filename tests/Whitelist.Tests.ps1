BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    function Reset-Server {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'; Ports = @(); DesiredState = 'Running' })
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; Volume = 'gsm-ut-data'; Ports = @(); DesiredState = 'Running' })
        }
    }
    # A ready server whose console answers like Minecraft; every command is recorded.
    function Set-FakeConsole {
        param([bool]$Healthy = $true, [string]$Answer = 'Added to the whitelist')
        $script:sent = [System.Collections.Generic.List[string]]::new()
        $script:answer = $Answer
        Mock Test-GameServerHealth -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Healthy = $Healthy } }.GetNewClosure()
        Mock Invoke-GsmConsoleCommand -ModuleName GameServerManager -MockWith { $script:sent.Add($Command); $script:answer }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Get-GameServerWhitelist' {
    BeforeEach { Reset-Server }

    It 'reads the players and the on/off switch from the game files' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            @{ 'whitelist.json' = '[{"uuid":"1","name":"Steve"},{"uuid":"2","name":"Alex"}]'; 'server.properties' = "motd=hi`nwhite-list=true`npvp=true" }
        }
        $wl = Get-GameServerWhitelist -Name 'mc'
        $wl.Players | Should -Be @('Alex', 'Steve')
        $wl.Enabled | Should -BeTrue
    }

    It 'shows an empty, switched-off list for a server that never started' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { @{ 'whitelist.json' = $null; 'server.properties' = $null } }
        $wl = Get-GameServerWhitelist -Name 'mc'
        @($wl.Players).Count | Should -Be 0
        $wl.Enabled | Should -BeFalse
    }

    It 'refuses games without a whitelist and says what to use instead' {
        { Get-GameServerWhitelist -Name 'ut' } | Should -Throw '*geen whitelist*serverwachtwoord*'
    }
}

Describe 'Add/Remove-GameServerWhitelistPlayer' {
    BeforeEach { Reset-Server }

    It 'sends the commands at once to a ready server' {
        Set-FakeConsole
        (Add-GameServerWhitelistPlayer -Name 'mc' -Player 'Steve', 'Alex' -Enable).State | Should -Be 'Applied'
        $script:sent | Should -Be @('whitelist add Steve', 'whitelist add Alex', 'whitelist on')
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'Whitelist' | Select-Object -First 1).result | Should -Be 'Success'
    }

    It 'queues the commands while the server is not ready' {
        Set-FakeConsole -Healthy $false
        (Add-GameServerWhitelistPlayer -Name 'mc' -Player 'Steve').State | Should -Be 'Queued'
        $script:sent | Should -HaveCount 0
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).PendingCommands | Should -Be @('whitelist add Steve')
    }

    It 'throws with the game answer when the player does not exist' {
        Set-FakeConsole -Answer 'That player does not exist'
        { Add-GameServerWhitelistPlayer -Name 'mc' -Player 'Nobody123' } | Should -Throw '*does not exist*'
    }

    It 'refuses names that are not Minecraft names, before sending anything' {
        Set-FakeConsole
        { Add-GameServerWhitelistPlayer -Name 'mc' -Player 'a b' } | Should -Throw '*Ongeldige spelersnaam*'
        { Remove-GameServerWhitelistPlayer -Name 'mc' -Player 'x;stop' } | Should -Throw '*Ongeldige spelersnaam*'
        $script:sent | Should -HaveCount 0
    }

    It 'removes players and switches the list on and off' {
        Set-FakeConsole -Answer 'ok'
        Remove-GameServerWhitelistPlayer -Name 'mc' -Player 'Steve' | Out-Null
        Disable-GameServerWhitelist -Name 'mc' | Out-Null
        Enable-GameServerWhitelist -Name 'mc' | Out-Null
        $script:sent | Should -Be @('whitelist remove Steve', 'whitelist off', 'whitelist on')
    }
}

Describe 'Queued commands (Invoke-GsmPendingCommand)' {
    BeforeEach { Reset-Server }

    It 'sends the queued commands and clears the queue' {
        InModuleScope GameServerManager { $null = Update-GsmServerRecord -Name 'mc' -Change { param($x) $x.PendingCommands = @('whitelist add Steve', 'whitelist on') } }
        Set-FakeConsole -Answer 'ok'
        InModuleScope GameServerManager { Invoke-GsmPendingCommand -Name 'mc' } | Should -Be 2
        $script:sent | Should -Be @('whitelist add Steve', 'whitelist on')
        @((InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).PendingCommands) | Should -HaveCount 0
    }

    It 'drops a command the game refuses (logged), so it is not retried forever' {
        InModuleScope GameServerManager { $null = Update-GsmServerRecord -Name 'mc' -Change { param($x) $x.PendingCommands = @('whitelist add Typo1') } }
        Set-FakeConsole -Answer 'That player does not exist'
        InModuleScope GameServerManager { Invoke-GsmPendingCommand -Name 'mc' } | Should -Be 1
        @((InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).PendingCommands) | Should -HaveCount 0
        (Get-GsmLog -Server 'mc' -Level ERROR | Select-Object -First 1).result | Should -Be 'Failed'
    }

    It 'keeps the queue when the server cannot be reached' {
        InModuleScope GameServerManager { $null = Update-GsmServerRecord -Name 'mc' -Change { param($x) $x.PendingCommands = @('whitelist add Steve') } }
        Mock Invoke-GsmConsoleCommand -ModuleName GameServerManager -MockWith { throw 'container not running' }
        InModuleScope GameServerManager { Invoke-GsmPendingCommand -Name 'mc' } | Should -Be 0
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).PendingCommands | Should -Be @('whitelist add Steve')
    }
}
