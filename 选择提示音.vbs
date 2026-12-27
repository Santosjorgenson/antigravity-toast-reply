Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
psScript = scriptDir & "\scripts\pick-sound.ps1"
WshShell.Run "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File """ & psScript & """", 1, False
