' Silent start of Grok Studio (no console window)
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = scriptDir & "\GrokStudio.ps1"
If Not fso.FileExists(ps1) Then
  ps1 = scriptDir & "\GrokLauncher.ps1"
End If
ps = "powershell.exe"
args = "-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & ps1 & """"
sh.Run ps & " " & args, 0, False
