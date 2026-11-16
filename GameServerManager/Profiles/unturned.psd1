# Game profile for Unturned (Steam app 1110390).
# Image docs: https://github.com/ich777/docker-steamcmd-server/tree/unturned
@{
    Id           = 'unturned'
    DisplayName  = 'Unturned'
    Image        = 'ich777/steamcmd:unturned'
    DataPath     = '/serverdata/serverfiles'
    Interactive  = $true

    # Unturned uses UDP: the game port and the Steam query port (game port + 1).
    Ports        = @(
        @{ Name = 'game';  ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
        @{ Name = 'query'; ContainerPort = 27016; Protocol = 'udp'; DefaultHostPort = 27016 }
    )

    Environment  = @{
        GAME_ID     = '1110390'
        GAME_NAME   = 'unturned'
        GAME_PARAMS = '-pei -normal -nosync -pve'
        GAME_PORT   = '27015'
        VALIDATE    = ''
        ROCKET_MOD  = ''
    }

    MemoryEnv    = $null

    # TODO: Unturned reads its password from Servers/<name>/Server/Commands.dat.
    # The image has no env var for it, so passwords need a Commands.dat step (not built yet).
    PasswordEnv  = $null

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 6 }

    # Servers/<name>/ holds the world (Level), players and config (Commands.dat).
    BackupPaths  = @('Servers')

    # UNVERIFIED: check against real server output once Docker runs, then adjust.
    ReadyPattern = 'Loading level: 100%'
    # First start downloads the game through SteamCMD (several GB).
    StartupTimeoutSeconds = 1800

    Console      = @{ Method = 'Attach' }
    Commands     = @{
        Save = 'save'
        Say  = 'say {0}'
        Kick = 'kick {0}'
        Give = 'give {0}/{1}/{2}'
    }
}
