# Builds the database in Docker, answers the business questions and runs the SQL tests.
# DELETES and rebuilds the hub database's schemas. Exits with an error if anything fails.
#   powershell -ExecutionPolicy Bypass -File run_all.ps1 [-Container labdb] [-Port 5432]
param(
    [string]$Container = "labdb",
    [int]$Port = 5432
)
Set-Location $PSScriptRoot

function Stop-OnFailure([string]$Step) {
    if ($LASTEXITCODE -ne 0) { Write-Host "Failed: $Step" -ForegroundColor Red; exit 1 }
}

$known = docker ps -a --format "{{.Names}}"
Stop-OnFailure "talking to Docker. Is Docker Desktop running?"
if ($known -contains $Container) {
    docker start $Container | Out-Null
} else {
    docker run --name $Container -e POSTGRES_PASSWORD=lab -p "${Port}:5432" -d postgres:17 | Out-Null
}
Stop-OnFailure "starting the container $Container"

# PostgreSQL accepts network connections only once its first-time setup has finished.
foreach ($attempt in 1..60) {
    docker exec $Container pg_isready -q -h 127.0.0.1 -U postgres
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 1
}
Stop-OnFailure "waiting for PostgreSQL to start in $Container"

$exists = docker exec $Container psql -U postgres -At -c "SELECT count(*) FROM pg_database WHERE datname = 'hub'"
Stop-OnFailure "looking for the hub database"
if ($exists -eq "0") { docker exec $Container createdb -U postgres hub; Stop-OnFailure "creating the hub database" }

docker exec $Container mkdir -p /hub; Stop-OnFailure "preparing the container"
docker cp data/. "${Container}:/data"; Stop-OnFailure "copying data"
docker cp exploration "${Container}:/hub"; Stop-OnFailure "copying exploration"
docker cp sql "${Container}:/hub"; Stop-OnFailure "copying sql"

docker exec -e PGOPTIONS="-c client_min_messages=warning" $Container psql -U postgres -d hub -q -f /hub/sql/run_all.sql
Stop-OnFailure "building the database"

Write-Host "`nTests"
$failed = $false
foreach ($test in Get-ChildItem sql\tests\test_*.sql) {
    $output = docker exec $Container psql -U postgres -d hub -q -t -f "/hub/sql/tests/$($test.Name)"
    $stopped = $LASTEXITCODE -ne 0
    $passes = @($output -match '^ *PASS').Count
    $fails = @($output -match '^ *FAIL')
    if ($stopped -or $passes -eq 0 -or $fails.Count -gt 0) {
        Write-Host "FAILED  $($test.Name)" -ForegroundColor Red
        $fails | Write-Host
        $failed = $true
    } else {
        Write-Host "passed  $($test.Name) ($passes checks)"
    }
}
if ($failed) { Write-Host "Some tests failed" -ForegroundColor Red; exit 1 }
Write-Host "All tests passed"
