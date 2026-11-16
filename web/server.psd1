# Pode server configuration. Installing a server downloads the image first, so requests may take minutes.
@{
    Server = @{
        Request = @{ Timeout = 900 }
    }
}
