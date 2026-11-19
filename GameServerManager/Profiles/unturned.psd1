# Game profile for Unturned (Steam app 1110390).
# Image docs: https://github.com/ich777/docker-steamcmd-server/tree/unturned
@{
    Id           = 'unturned'
    DisplayName  = 'Unturned'
    Image        = 'ich777/steamcmd:unturned'
    DataPath     = '/serverdata/serverfiles'
    Interactive  = $false

    # Unturned uses one UDP port for players and the Steam query (A2S): verified with a query,
    # and in Internet mode the server only listens on this port (27016 stays unused).
    Ports        = @(
        @{ Name = 'game'; ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
    )

    Environment  = @{
        GAME_ID     = '1110390'
        GAME_NAME   = 'unturned'
        # +InternetServer/Default is added by the wrapper below, at the END of the command line:
        # Unturned reads everything after '+InternetServer/' as the server id, and the image puts
        # '-port:... -sv' after GAME_PARAMS.
        GAME_PARAMS = '-pei -normal -nosync -pve'
        GAME_PORT   = '27015'
        VALIDATE    = ''
        ROCKET_MOD  = ''
    }

    MemoryEnv    = $null

    # Join password: line "Password <x>" in the server's Commands.dat.
    PasswordEnv  = $null
    PasswordFile = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'Password' }

    # Steam Game Server Login Token (GSLT): line "GSLT <token>" in Commands.dat. Without it the
    # server says it "cannot be joined over the Internet" (verified in its log). Guide:
    # docs/unturned-gslt.md
    LoginTokenFile = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'GSLT'; Guide = 'https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html' }

    # Players can join with this code (Connect Directly) without knowing the IP. Without a GSLT
    # the code changes on every start. Verified log line: "Server Code: 90297633548510233".
    ServerCodePattern = 'Server Code: (\d+)'
    # Verified: with a wrong token the server stops at "Waiting for Steam servers" and never
    # loads the map (not even for LAN players), logging this line.
    LoginTokenErrorPattern = '(GSLT\) is invalid)'

    # Container memory limit = the server's MemoryGB + this.
    MemoryOverheadGB = 1

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 6 }

    # The image updates the game through SteamCMD on every start, and Steam only offers the
    # newest version. The wrapper below skips that update once the game is installed, unless
    # this file exists in DataPath: Update-GameServer creates it and restarts the server.
    Version      = @{ Method = 'FlagFile'; Path = '.gsm-update' }

    # Servers/Default/ holds the world (Level), players and config (Commands.dat).
    BackupPaths  = @('Servers')

    # Verified: last line once the map has loaded.
    ReadyPattern = 'Loading level: 100%'
    # First start downloads the game through SteamCMD (several GB).
    StartupTimeoutSeconds = 1800

    # The wrapper makes three changes to the image's start scripts (copies in /tmp):
    # 1. start-server.sh: '+InternetServer/Default' at the end of the command line, so the server
    #    runs as an Internet server (Server Code, GSLT) instead of a LAN-only server.
    # 2. start.sh: Unturned only reads console commands from a terminal (TTY), and the image runs
    #    the server in the background with stdin = /dev/null. The server now gets a terminal
    #    ('script') fed from the file /tmp/console.in.
    # 3. start-server.sh: no '+app_update' (game update) once the game is installed, unless the
    #    update flag file (Version.Path) exists; the flag is removed again. See Version above.
    Entrypoint   = '/bin/bash'
    Command      = @('-c', 'sed ''s/ -sv$/ -sv +InternetServer\/Default/'' /opt/scripts/start-server.sh > /tmp/start-server.sh && chmod 755 /tmp/start-server.sh && sed ''s/^su .*start-server\.sh.* &$/touch \/tmp\/console.in; tail -n0 -F \/tmp\/console.in | script -qfec \x22su ${USER} -c \/tmp\/start-server.sh\x22 \/dev\/null \&/'' /opt/scripts/start.sh > /tmp/start.sh && if [ -f /serverdata/serverfiles/Unturned_Headless.x86_64 ] && [ ! -f /serverdata/serverfiles/.gsm-update ]; then sed -i ''s/+app_update .*\\$/\\/'' /tmp/start-server.sh && echo ---GSM: game update skipped, use Update-GameServer---; fi; rm -f /serverdata/serverfiles/.gsm-update; exec bash /tmp/start.sh')

    # SIGTERM kills the server without saving, so stopping types 'shutdown' first.
    StopCommand  = 'shutdown'
    QuitCommands = @('shutdown')

    # A command is appended to /tmp/console.in (docker exec, works from any host, no TTY needed).
    # The server answers in its log, which is read for WaitMilliseconds after sending.
    Console      = @{ Method = 'Exec'; Command = @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in'); WaitMilliseconds = 1500 }
    # Printed when a save is done (verified); a backup waits for it before copying the files.
    SaveConfirmPattern = '(Successfully saved the game)'
    Commands     = @{
        Save = 'save'
        Say  = 'say {0}'
        Kick = 'kick {0}'
        Give = 'give {0}/{1}/{2}'
    }
}
