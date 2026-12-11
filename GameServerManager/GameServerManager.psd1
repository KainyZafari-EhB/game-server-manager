@{
    RootModule        = 'GameServerManager.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '6d3f6f52-6c1e-4a57-9a3e-2f1b6c9e8d41'
    Author            = 'Kainy Zafari'
    Description       = 'Beheert gameservers in Docker-containers over meerdere hosts via PowerShell Remoting.'
    PowerShellVersion = '7.4'

    FunctionsToExport = @(
        # Config & logging
        'Initialize-GsmConfig', 'Get-GsmSetting', 'Get-GsmLog', 'Invoke-GsmLogRotation', 'Set-GsmAuditUser'
        # Hosts
        'Get-GsmHost', 'Add-GsmHost', 'Remove-GsmHost', 'Test-GsmHost', 'Get-GsmHostResource'
        # Game profiles
        'Get-GameProfile', 'New-GameProfile', 'Remove-GameProfile', 'Test-GameProfile'
        # Servers
        'New-GameServer', 'Get-GameServer', 'Start-GameServer', 'Stop-GameServer', 'Remove-GameServer',
        'Test-GameServerHealth', 'Test-GameServerQuery', 'Get-GameServerUsage', 'Set-GameServerLoginToken', 'Get-GameServerJoinInfo', 'Send-GameServerCommand', 'Save-GameServer', 'Get-GameServerOutput'
        # Ready-made actions (buttons)
        'Get-GameServerAction', 'Invoke-GameServerAction', 'Get-GameServerCatalog', 'Set-GameServerCheatMode',
        'Get-GameServerWhitelist', 'Set-GameServerWhitelist', 'Add-GameServerWhitelist', 'Remove-GameServerWhitelist'
        # Updates
        'Update-GameServer', 'Test-GameServerUpdate', 'Move-GameServer', 'Set-GameServerMemory'
        # Backups
        'Backup-GameServer', 'Get-GameServerBackup', 'Restore-GameServer', 'Copy-GameServerBackup', 'Set-GameServerBackup'
        # Monitoring
        'Invoke-GameServerMonitor', 'Invoke-GsmScheduledTask', 'Start-GsmScheduler'
        # Reports and notifications
        'New-GsmReport', 'Get-GsmReport', 'Set-GsmNotification', 'Get-GsmNotification', 'Send-GsmTestNotification'
        # Web interface users
        'Set-GsmWebUser', 'Get-GsmWebUser', 'Remove-GsmWebUser', 'Test-GsmWebCredential'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
