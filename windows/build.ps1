$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    go run github.com/akavel/rsrc@v0.10.2 -arch amd64 -ico orbit.ico -o orbit_windows_amd64.syso
    if ($LASTEXITCODE) { throw 'Icon packaging failed' }
    go build -trimpath -buildvcs=false -ldflags '-H=windowsgui -s -w' -o Orbit.exe .
    if ($LASTEXITCODE) { throw 'Windows build failed' }
    Get-FileHash Orbit.exe -Algorithm SHA256
} finally {
    Pop-Location
}
