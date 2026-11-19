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
    Command      = @('-c', 'trap "echo stopping; exit 0" TERM; echo "Starting fake version $VERSION"; mkdir -p /data/world; [ -f /data/world/level.txt ] || echo "world made by $VERSION" > /data/world/level.txt; [ "$VERSION" = broken ] && exit 1; sleep 2; echo READY; touch /tmp/console.in; while true; do if [ -s /tmp/console.in ]; then c=$(cat /tmp/console.in); : > /tmp/console.in; case "$c" in *save*) echo Saved;; *shutdown*) echo bye; exit 0;; *crash*) exit 3;; esac; fi; sleep 1 & wait $!; done')
    Console      = @{ Method = 'Exec'; Command = @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in'); WaitMilliseconds = 1200 }
    Commands     = @{ Save = 'save' }
}
