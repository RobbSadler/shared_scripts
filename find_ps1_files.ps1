$pathDirs = $Env:PATH.Split(';')

foreach ($dir in $pathDirs) {
  if (Test-Path -Path $dir) {
    Get-ChildItem -Path $dir -Filter "*.ps1" -ErrorAction SilentlyContinue | ForEach-Object {
      Write-Host $_.FullName
    }
  }
}