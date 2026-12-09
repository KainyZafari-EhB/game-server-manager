# Pode server configuration. Installing a server downloads the image first, and updating a Steam
# game (Unturned) may download and check gigabytes before it is ready, so requests may take long:
# longer than the longest start-up time of a game (Unturned: 1800 s).
@{
    Server = @{
        Request = @{ Timeout = 2700 }
    }
}
