# Unit tests for the ready-made actions (buttons), cheats and name lists (Public/Actions.ps1).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function Get-HostScriptKind { param($ScriptBlock) $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() } }

    # Fake host: remembers the commands and config lines, returns a small item list.
    function Set-FakeActionHost {
        $script:Fake = @{ Calls = [System.Collections.Generic.List[string]]::new(); CatalogReads = 0 }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            switch (Get-HostScriptKind $ScriptBlock) {
                'ExecCommand' { $script:Fake.Calls.Add("exec:$($ArgumentList[2])"); 'ok' }
                'SetConfigLine' { $script:Fake.Calls.Add("set:$($ArgumentList[1]):$($ArgumentList[2]):$($ArgumentList[3])") }
                'RemoveConfigLine' { $script:Fake.Calls.Add("remove:$($ArgumentList[1]):$($ArgumentList[2])") }
                'CatalogList' {
                    $script:Fake.CatalogReads++
                    "ID 121 $([char]0xFEFF)Name Military Knife"   # with the byte order mark of the game files
                    'ID 363 Name Maplestrike'
                    'ID 54 Name Ambulance'
                    'ID 168 Name Ambulance'
                    'Name APC'                                    # newer asset without ID
                    'ID 1444'                                     # no name: skipped
                }
                'CatalogExec' {
                    $script:Fake.CatalogReads++
                    $script:Fake.Calls.Add("catalog:$($ArgumentList[0])")
                    "diamond_sword`tDiamond Sword"
                    "oak_planks`tOak Planks`r"
                    "tnt`t"                                       # no name: the id is shown
                    'Picked up _JAVA_OPTIONS'                     # java noise without a tab: skipped
                    "bad id;rm`tEvil"                             # an id a command could misread: skipped
                }
                default { throw "unexpected host script $_" }
            }
        }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'ut'; Status = 'Stopped' } }
    }

    function Reset-UtRecord {
        param([bool]$Cheats = $false)
        InModuleScope GameServerManager -Parameters @{ C = $Cheats } {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; Volume = 'gsm-ut-data'; Ports = @()
                DesiredState = 'Running'; Cheats = $C })
        }
        Remove-Item (Join-Path $env:GSM_HOME 'cache') -Recurse -Force -ErrorAction SilentlyContinue
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Action profile data' {
    It 'every placeholder in a template has a field, and every field is used' {
        foreach ($a in (Get-GameProfile -Id unturned).Actions) {
            $holes = @([regex]::Matches($a.Template, '\{(\w+)\}') | ForEach-Object { $_.Groups[1].Value })
            $names = @($a.Fields | Where-Object { $_ } | ForEach-Object { $_.Name })
            ($holes | Sort-Object) -join ',' | Should -Be (($names | Sort-Object) -join ',') -Because "action $($a.Id)"
        }
    }
}

Describe 'Building a command from an action' {
    BeforeAll {
        $script:Give = @{ Template = 'give {player}/{item}/{amount}'; Fields = @(
            @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
            @{ Name = 'item'; Label = 'Item'; Type = 'catalog'; Catalog = 'item' }
            @{ Name = 'amount'; Label = 'Aantal'; Type = 'number'; Min = 1; Max = 100; Default = 1 }) }
        $script:Items = @{ item = @([pscustomobject]@{ Id = 121; Name = 'Military Knife' }, [pscustomobject]@{ Id = 54; Name = 'Ambulance' }, [pscustomobject]@{ Id = 168; Name = 'Ambulance' }) }
    }

    It 'takes the text ID from a Minecraft list entry, but not words in brackets that are no ID' {
        InModuleScope GameServerManager -Parameters @{ A = $script:Give } {
            $mc = @{ item = @([pscustomobject]@{ Id = 'diamond_sword'; Name = 'Diamond Sword' }, [pscustomobject]@{ Id = 'oak_planks'; Name = 'Oak Planks' }) }
            ConvertTo-GsmActionCommand -Action $A -Values @{ player = 'Steve'; item = 'Diamond Sword (diamond_sword)'; amount = 2 } -Catalogs $mc | Should -Be 'give Steve/diamond_sword/2'
            ConvertTo-GsmActionCommand -Action $A -Values @{ player = 'Steve'; item = 'Oak Planks'; amount = 2 } -Catalogs $mc | Should -Be 'give Steve/oak_planks/2'
            ConvertTo-GsmActionCommand -Action $A -Values @{ player = 'Steve'; item = 'Maplestrike (Blue)'; amount = 1 } -Catalogs $mc | Should -Be 'give Steve/Maplestrike (Blue)/1'
        }
    }

    It 'fills in the template and uses the default for an empty field' {
        InModuleScope GameServerManager -Parameters @{ A = $script:Give; C = $script:Items } {
            ConvertTo-GsmActionCommand -Action $A -Values @{ player = 'Kainy'; item = '363'; amount = '' } -Catalogs $C | Should -Be 'give Kainy/363/1'
        }
    }

    It 'turns an item name or a suggestion "Name (ID)" into the ID' -TestCases @(
        @{ Item = 'Military Knife'; Expected = 'give Kainy/121/2' }
        @{ Item = 'Military Knife (121)'; Expected = 'give Kainy/121/2' }
        @{ Item = 'Ambulance (168)'; Expected = 'give Kainy/168/2' }
        @{ Item = 'Ambulance'; Expected = 'give Kainy/Ambulance/2' }      # two with this name: the game decides
        @{ Item = 'Unknown Thing'; Expected = 'give Kainy/Unknown Thing/2' }
    ) {
        InModuleScope GameServerManager -Parameters @{ A = $script:Give; C = $script:Items; I = $Item } {
            ConvertTo-GsmActionCommand -Action $A -Values @{ player = 'Kainy'; item = $I; amount = '2' } -Catalogs $C
        } | Should -Be $Expected
    }

    It 'refuses values that could change the command' -TestCases @(
        @{ Values = @{ player = 'a/b'; item = '1' }; Message = "*'/'*" }
        @{ Values = @{ player = "a`nshutdown"; item = '1' }; Message = '*regeleinde*' }
        @{ Values = @{ player = 'x'; item = '1'; amount = '999' }; Message = '*tussen 1 en 100*' }
        @{ Values = @{ player = 'x'; item = '1'; amount = 'veel' }; Message = '*getal*' }
        @{ Values = @{ item = '1' }; Message = "*Vul 'Speler' in*" }
    ) {
        InModuleScope GameServerManager -Parameters @{ A = $script:Give; V = $Values } {
            { ConvertTo-GsmActionCommand -Action $A -Values $V } | Should -Throw
        }
        $err = InModuleScope GameServerManager -Parameters @{ A = $script:Give; V = $Values } {
            try { ConvertTo-GsmActionCommand -Action $A -Values $V } catch { $_.Exception.Message }
        }
        $err | Should -BeLike $Message
    }

    It 'only accepts one of the listed choices' {
        InModuleScope GameServerManager {
            $w = @{ Template = 'weather {weather}'; Fields = @(@{ Name = 'weather'; Label = 'Weer'; Type = 'choice'; Options = @(@{ Value = 'none' }, @{ Value = 'storm' }) }) }
            ConvertTo-GsmActionCommand -Action $w -Values @{ weather = 'storm' } | Should -Be 'weather storm'
            { ConvertTo-GsmActionCommand -Action $w -Values @{ weather = 'lava' } } | Should -Throw '*Ongeldige keuze*'
        }
    }
}

Describe 'Running actions' {
    BeforeEach { Set-FakeActionHost }

    It 'lists the Unturned actions and marks the cheat actions unavailable while cheats are off' {
        Reset-UtRecord -Cheats $false
        $acts = Get-GameServerAction -Name ut
        ($acts | Where-Object Id -eq 'give').Available | Should -BeFalse
        ($acts | Where-Object Id -eq 'day').Available | Should -BeTrue
    }

    It 'refuses a cheat action while cheats are off, without sending anything' {
        Reset-UtRecord -Cheats $false
        { Invoke-GameServerAction -Name ut -Action give -Values @{ player = 'x'; item = '1' } } | Should -Throw '*cheats*'
        $script:Fake.Calls | Where-Object { $_ -like 'exec:*' } | Should -BeNullOrEmpty
    }

    It 'sends the built command, with the item name turned into its ID' {
        Reset-UtRecord -Cheats $true
        Invoke-GameServerAction -Name ut -Action give -Values @{ player = 'Kainy'; item = 'Military Knife'; amount = '3' } | Should -Be 'ok'
        $script:Fake.Calls | Should -Contain 'exec:give Kainy/121/3'
        (Get-GsmLog -Server ut -First 1).message | Should -BeLike "*give Kainy/121/3*"
    }

    It 'runs an action without fields' {
        Reset-UtRecord
        Invoke-GameServerAction -Name ut -Action night | Out-Null
        $script:Fake.Calls | Should -Contain 'exec:night'
    }

    It 'refuses an unknown action' {
        Reset-UtRecord
        { Invoke-GameServerAction -Name ut -Action bogus } | Should -Throw '*Onbekende actie*'
    }
}

Describe 'Name lists' {
    BeforeEach { Set-FakeActionHost; Reset-UtRecord }

    It 'reads names and IDs from the game files, skipping entries without a name' {
        $list = @(Get-GameServerCatalog -Name ut -Catalog vehicle)
        $list.Count | Should -Be 5
        ($list | Where-Object Name -eq 'Military Knife').Id | Should -Be 121
        ($list | Where-Object Name -eq 'APC').Id | Should -BeNullOrEmpty
    }

    It 'keeps the list for a day instead of reading the files again' {
        Get-GameServerCatalog -Name ut -Catalog item | Out-Null
        Get-GameServerCatalog -Name ut -Catalog item | Out-Null
        $script:Fake.CatalogReads | Should -Be 1
        Get-GameServerCatalog -Name ut -Catalog item -Refresh | Out-Null
        $script:Fake.CatalogReads | Should -Be 2
    }

    It 'makes the Minecraft item list in the running container, and keeps it until the server starts again' {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'; Ports = @(); DesiredState = 'Running'; ReadyForStart = 'run-1' })
        }
        $list = @(Get-GameServerCatalog -Name mc -Catalog item)
        ($list.Id -join ',') | Should -Be 'diamond_sword,oak_planks,tnt'
        ($list | Where-Object Id -eq 'tnt').Name | Should -Be 'tnt'
        $script:Fake.Calls | Should -Contain 'catalog:gsm-mc'
        Get-GameServerCatalog -Name mc -Catalog item | Out-Null
        $script:Fake.CatalogReads | Should -Be 1
        InModuleScope GameServerManager { $r = Get-GsmServerRecord -Name mc; $r.ReadyForStart = 'run-2'; Save-GsmServerRecord -Record $r }
        @(Get-GameServerCatalog -Name mc -Catalog item).Count | Should -Be 3
        $script:Fake.CatalogReads | Should -Be 2
    }

    It 'reads "id<TAB>name" lines from a list script' {
        InModuleScope GameServerManager {
            $e = @(ConvertFrom-GsmCatalogLine -Lines "tnt`tTNT", "oak_planks`tOak Planks", 'no tab here', "Bad Id`tX")
            ($e.Id -join ',') | Should -Be 'oak_planks,tnt'
        }
    }

    It 'refuses a list the game does not have' {
        { Get-GameServerCatalog -Name ut -Catalog spells } | Should -Throw "*geen lijst*"
    }
}

Describe 'Cheats' {
    BeforeEach { Set-FakeActionHost; Reset-UtRecord }

    It 'writes the Cheats line and remembers it' {
        Set-GameServerCheatMode -Name ut -Enabled $true
        $script:Fake.Calls | Should -Contain 'set:Servers/Default/Server/Commands.dat:Cheats:'
        (Get-GameServerAction -Name ut | Where-Object Id -eq 'give').Available | Should -BeTrue
    }

    It 'removes the line again when turned off' {
        Set-GameServerCheatMode -Name ut -Enabled $true
        Set-GameServerCheatMode -Name ut -Enabled $false
        $script:Fake.Calls | Should -Contain 'remove:Servers/Default/Server/Commands.dat:Cheats'
        (Get-GameServerAction -Name ut | Where-Object Id -eq 'give').Available | Should -BeFalse
    }

    It 'refuses a game without a cheats setting' {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'; Ports = @(); DesiredState = 'Stopped' })
        }
        { Set-GameServerCheatMode -Name mc -Enabled $true } | Should -Throw '*geen cheats*'
    }
}
