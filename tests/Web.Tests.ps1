# Unit tests for the HTML helpers of the web interface (web/GsmWeb.psm1).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    # Stand-in for Pode's token function, so the helpers run without a web server.
    function global:New-PodeCsrfToken { 'test-token' }
    Import-Module (Join-Path $PSScriptRoot '..' 'web' 'GsmWeb.psm1') -Force
}
AfterAll {
    Remove-Module GsmWeb -ErrorAction SilentlyContinue
    Remove-Item function:global:New-PodeCsrfToken -ErrorAction SilentlyContinue
    Clear-GsmTestEnvironment
}

Describe 'HTML encoding' {
    It 'encodes everything that goes into a page' {
        E '<script>"x" & y</script>' | Should -Be '&lt;script&gt;&quot;x&quot; &amp; y&lt;/script&gt;'
    }
}

Describe 'Status display' {
    It 'shows statuses in Dutch with a colour' -TestCases @(
        @{ Status = 'Running'; Label = 'Draait'; Class = 'ok' }
        @{ Status = 'Stopped'; Label = 'Gestopt'; Class = 'muted' }
        @{ Status = 'Crashed'; Label = 'Gecrasht'; Class = 'bad' }
        @{ Status = 'Recovered'; Label = 'Hersteld'; Class = 'info' }
        @{ Status = 'Unknown'; Label = 'Onbekend (host onbereikbaar)'; Class = 'warn' }
        @{ Status = 'Missing'; Label = 'Container ontbreekt'; Class = 'bad' }
    ) {
        Get-GsmStatusLabel $Status | Should -Be $Label
        Get-GsmBadgeHtml $Status | Should -Be "<span class=`"badge $Class`">$Label</span>"
    }
    It 'keeps unknown statuses as they are' {
        Get-GsmStatusLabel 'Whatever' | Should -Be 'Whatever'
    }
    It 'only colours warnings and errors in the logs' {
        Get-GsmLevelClass 'INFO' | Should -Be ''
        Get-GsmLevelClass 'WARNING' | Should -Be 'warn'
        Get-GsmLevelClass 'ERROR' | Should -Be 'bad'
        Get-GsmLevelClass 'DEBUG' | Should -Be 'muted'
    }
    It 'maps game ids to their display names' {
        (Get-GsmGameNameMap)['minecraft-java'] | Should -Be 'Minecraft (Java Edition)'
        (Get-GsmGameNameMap)['unturned'] | Should -Be 'Unturned'
    }
}

Describe 'Server buttons' {
    It 'offers Stop, not Start, for a running server' {
        $html = Get-GsmServerActionHtml -Name 'mc' -Status 'Running' -Detail
        $html | Should -Match '/servers/mc/stop'
        $html | Should -Match '/servers/mc/save'
        $html | Should -Not -Match '/servers/mc/start'
    }
    It 'offers Start, not Stop, for a stopped or crashed server' -TestCases @(@{ S = 'Stopped' }, @{ S = 'Crashed' }) {
        $html = Get-GsmServerActionHtml -Name 'mc' -Status $S
        $html | Should -Match '/servers/mc/start'
        $html | Should -Not -Match '/servers/mc/stop'
    }
    It 'offers to repair a server whose container is missing' {
        Get-GsmServerActionHtml -Name 'mc' -Status 'Missing' | Should -Match '/servers/mc/repair'
    }
    It 'colours join notes by level and links the token help' {
        Get-GsmNoteHtml -Note ([pscustomobject]@{ Level = 'error'; Message = 'kapot'; Help = $null }) | Should -Match 'flash error'
        $html = Get-GsmNoteHtml -Note ([pscustomobject]@{ Level = 'warning'; Message = 'Geen token. Zie docs/unturned-gslt.md.'; Help = 'gslt' })
        $html | Should -Match 'flash warn'
        $html | Should -Match 'href="/help/gslt"'
        $html | Should -Not -Match 'docs/unturned'
    }
    It 'offers no actions when the host is unreachable' {
        Get-GsmServerActionHtml -Name 'mc' -Status 'Unknown' | Should -Not -Match '<form'
    }
    It 'puts a CSRF token and a busy text in every button form' {
        $html = Get-GsmButtonHtml -Action '/x' -Label 'Go' -Busy 'Bezig...'
        $html | Should -Match 'name="pode.csrf" value="test-token"'
        $html | Should -Match 'data-busy="Bezig..."'
    }
    It 'encodes the server name in the URL' {
        Get-GsmServerActionHtml -Name 'a b' -Status 'Stopped' | Should -Match '/servers/a%20b/start'
    }
}

Describe 'Web server script' {
    It 'has no syntax errors' {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..' 'web' 'Start-GsmWeb.ps1'), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
    It 'only calls exported module functions (private ones fail inside Pode)' {
        $exported = (Import-PowerShellDataFile (Join-Path $PSScriptRoot '..' 'GameServerManager' 'GameServerManager.psd1')).FunctionsToExport
        $helpers = (Get-Command -Module GsmWeb).Name
        $text = (Get-Content (Join-Path $PSScriptRoot '..' 'web' 'Start-GsmWeb.ps1') -Raw) + (Get-Content (Join-Path $PSScriptRoot '..' 'web' 'GsmWeb.psm1') -Raw)
        $used = [regex]::Matches($text, '\b[A-Z][a-z]+-(?:Gsm|Game)[A-Za-z]+') | ForEach-Object Value | Sort-Object -Unique
        $used | Where-Object { $_ -notin $exported -and $_ -notin $helpers -and $_ -ne 'Start-GsmWeb' } | Should -BeNullOrEmpty
    }
}
