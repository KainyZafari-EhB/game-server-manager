# Game profile for Unturned (Steam app 1110390).
# Image docs: https://github.com/ich777/docker-steamcmd-server/tree/unturned
@{
    Id           = 'unturned'
    DisplayName  = 'Unturned'
    Image        = 'ich777/steamcmd:unturned'
    DataPath     = '/serverdata/serverfiles'
    Interactive  = $false

    # Unturned uses one UDP port for players and the Steam query (A2S); verified with a query.
    Ports        = @(
        @{ Name = 'game'; ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
    )

    Environment  = @{
        GAME_ID     = '1110390'
        GAME_NAME   = 'unturned'
        # No +InternetServer/<id> here: the image appends '-port:... -sv' after GAME_PARAMS and
        # Unturned would read that as part of the id. Without it the server uses Servers/Default.
        GAME_PARAMS = '-pei -normal -nosync -pve'
        GAME_PORT   = '27015'
        VALIDATE    = ''
        ROCKET_MOD  = ''
    }

    MemoryEnv    = $null

    # Join password: line "Password <x>" in the server's Commands.dat.
    PasswordEnv  = $null
    PasswordFile = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'Password' }

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 6 }

    # Servers/Default/ holds the world (Level), players and config (Commands.dat).
    BackupPaths  = @('Servers')

    # Verified: last line once the map has loaded.
    ReadyPattern = 'Loading level: 100%'
    # First start downloads the game through SteamCMD (several GB).
    StartupTimeoutSeconds = 1800

    # Unturned only reads console commands from a terminal (TTY), and the image's start.sh runs
    # the server in the background with stdin = /dev/null. This wrapper runs a copy of start.sh
    # in which the server gets a terminal ('script') fed from the file /tmp/console.in.
    Entrypoint   = '/bin/bash'
    Command      = @('-c', 'sed ''s/^su .*start-server\.sh.* &$/touch \/tmp\/console.in; tail -n0 -F \/tmp\/console.in | script -qfec \x22su ${USER} -c \/opt\/scripts\/start-server.sh\x22 \/dev\/null \&/'' /opt/scripts/start.sh > /tmp/start.sh && exec bash /tmp/start.sh')

    # SIGTERM kills the server without saving, so stopping types 'shutdown' first.
    StopCommand  = 'shutdown'

    # A command is appended to /tmp/console.in (docker exec, works from any host, no TTY needed).
    # The server answers in its log, which is read for WaitMilliseconds after sending.
    Console      = @{ Method = 'Exec'; Command = @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in'); WaitMilliseconds = 1500 }
    Commands     = @{
        Save = 'save'
        Say  = 'say {0}'
        Kick = 'kick {0}'
        Give = 'give {0}/{1}/{2}'
    }
}
