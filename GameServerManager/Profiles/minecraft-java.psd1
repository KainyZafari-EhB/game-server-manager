# Game profile: all game-specific knowledge lives here, as data.
# Image docs: https://docker-minecraft-server.readthedocs.io/
@{
    Id           = 'minecraft-java'
    DisplayName  = 'Minecraft (Java Edition)'
    Image        = 'itzg/minecraft-server:latest'
    DataPath     = '/data'
    Interactive  = $false

    Ports        = @(
        @{ Name = 'game'; ContainerPort = 25565; Protocol = 'tcp'; DefaultHostPort = 25565 }
    )

    Environment  = @{
        EULA = 'TRUE'
        TYPE = 'VANILLA'
    }

    # Heap size passed to the JVM, filled with the server's memory in GB.
    MemoryEnv    = @{ Name = 'MEMORY'; Format = '{0}G' }

    # Minecraft has no join password (use a whitelist instead).
    PasswordEnv  = $null

    # Container memory limit = the server's MemoryGB (Java heap) + this, for the JVM itself.
    MemoryOverheadGB = 1

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 5 }

    # The image downloads the Minecraft version in VERSION on every start; without it, it takes
    # the newest one, and a restart could upgrade the world (cannot be undone). So each server
    # gets a fixed version: the newest release when it is created (or -GameVersion), changed only
    # by Update-GameServer. LogPattern reads the version of servers made before this existed.
    Version      = @{
        Method         = 'Env'
        Env            = 'VERSION'
        LatestUrl      = 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json'
        LatestProperty = 'latest.release'
        LogPattern     = 'Starting minecraft server version (\S+)'
    }

    # Console commands that shut the server down: sent from the console they count as a stop
    # by the user, not as a crash.
    QuitCommands = @('stop')

    # What a backup contains (relative to DataPath): the worlds and the config files.
    BackupPaths  = @('world', 'world_nether', 'world_the_end', 'server.properties',
                     'ops.json', 'whitelist.json', 'banned-players.json', 'banned-ips.json')

    # Example: [Server thread/INFO]: Done (12.345s)! For help, type "help"
    ReadyPattern = 'Done \(\d+[.,]\d+s\)! For help'

    # Commands are sent with: docker exec <container> rcon-cli <command>
    Console      = @{ Method = 'Exec'; Command = @('rcon-cli') }
    Commands     = @{
        Save    = 'save-all flush'
        SaveOff = 'save-off'
        SaveOn  = 'save-on'
        Say     = 'say {0}'
        Kick    = 'kick {0}'
        Give    = 'give {0} {1} {2}'
    }
}
