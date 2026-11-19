# Stand-in game for tests/Integration/Invoke-LifecycleCheck.ps1: an alpine container that behaves like a
# game server (version line, ready line, console with save/shutdown/crash, a world folder), so the whole
# lifecycle can be checked against real Docker in seconds, without downloading a game.
@{
    Id           = 'fakegame'
    DisplayName  = 'Fake game (test)'
    Image        = 'alpine:3.20'
    DataPath     = '/data'
    Ports        = @( @{ Name = 'game'; ContainerPort = 31000; Protocol = 'tcp'; DefaultHostPort = 31000 } )
    MemoryOverheadGB = 1
    MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }
    BackupPaths  = @('world')
    ReadyPattern = 'READY'
    StartupTimeoutSeconds = 20
    Version      = @{ Method = 'Env'; Env = 'VERSION'; LogPattern = 'Starting fake version (\S+)' }
    StopCommand  = 'shutdown'
    QuitCommands = @('shutdown')
    SaveConfirmPattern = '(Saved)'
    Entrypoint   = '/bin/sh'
    Command      = @('-c', 'trap "echo stopping; exit 0" TERM; echo "Starting fake version $VERSION"; mkdir -p /data/world; [ -f /data/world/level.txt ] || echo "world made by $VERSION" > /data/world/level.txt; [ "$VERSION" = broken ] && exit 1; sleep 2; echo READY; touch /tmp/console.in /data/wl.txt; while true; do if [ -s /tmp/console.in ]; then cp /tmp/console.in /tmp/c; : > /tmp/console.in; while read -r c; do case "$c" in "whitelist add ghost") echo "That player does not exist";; "whitelist add "*) n=${c#whitelist add }; grep -qx "$n" /data/wl.txt || echo "$n" >> /data/wl.txt; echo "Added $n to the whitelist";; "whitelist remove "*) n=${c#whitelist remove }; grep -vx "$n" /data/wl.txt > /tmp/w; cat /tmp/w > /data/wl.txt; echo "Removed $n from the whitelist";; "whitelist on") echo white-list=true > /data/server.properties; echo "Whitelist is now turned on";; "whitelist off") echo white-list=false > /data/server.properties; echo "Whitelist is now turned off";; *save*) echo Saved;; *shutdown*) echo bye; exit 0;; *crash*) exit 3;; esac; done < /tmp/c; sed "s/.*/{\"name\":\"&\"}/" /data/wl.txt | paste -sd, - | sed "s/^/[/;s/$/]/" > /data/whitelist.json; fi; sleep 1 & wait $!; done')
    Console      = @{ Method = 'Exec'; Command = @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in'); WaitMilliseconds = 1200 }
    Commands     = @{ Save = 'save' }
    # Same commands and files as Minecraft; 'ghost' plays a name the game does not know.
    Whitelist    = @{
        File = 'whitelist.json'; StateFile = 'server.properties'; StatePattern = '(?m)^white-list=(true|false)'
        PlayerPattern = '^[A-Za-z0-9_]{3,16}$'
        Add = 'whitelist add {0}'; Remove = 'whitelist remove {0}'; On = 'whitelist on'; Off = 'whitelist off'
        ErrorPattern = 'does not exist'
    }
}
