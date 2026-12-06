Option Explicit

Private Sub Workbook_SheetFollowHyperlink(ByVal Sh As Object, ByVal Target As Hyperlink)
    Dim tip As String, marker As Long, anchor As String, i As Long
    Dim sourcePath As String, encodedPath As String, uri As String
    Dim browserPath As String, fileSystem As Object, launcher As Object

    If Sh.Name <> Me.Worksheets(1).Name Then Exit Sub
    tip = Target.ScreenTip
    marker = InStrRev(tip, "[")
    If marker = 0 Or Right$(tip, 1) <> "]" Then Exit Sub
    anchor = Mid$(tip, marker + 1, Len(tip) - marker - 1)
    If Len(anchor) <> 21 Or Left$(anchor, 5) <> "diff-" Then Exit Sub
    For i = 6 To Len(anchor)
        If Not Mid$(anchor, i, 1) Like "[0-9a-f]" Then Exit Sub
    Next i

    On Error GoTo Failed
    Set fileSystem = CreateObject("Scripting.FileSystemObject")
    sourcePath = fileSystem.BuildPath(Me.Path, "diff.html")
    If Not fileSystem.FileExists(sourcePath) Then
        MsgBox "diff.html を comparison.xlsm と同じフォルダーに置いてください。", vbExclamation
        Exit Sub
    End If
    browserPath = FindEdge(fileSystem)
    If Len(browserPath) = 0 Then
        MsgBox "このサンプルを開くには Microsoft Edge が必要です。", vbExclamation
        Exit Sub
    End If
    encodedPath = Application.WorksheetFunction.EncodeURL(Replace(sourcePath, "\", "/"))
    encodedPath = Replace(Replace(encodedPath, "%2F", "/"), "%3A", ":")
    If Left$(encodedPath, 2) = "//" Then
        uri = "file:" & encodedPath
    Else
        uri = "file:///" & encodedPath
    End If
    Set launcher = CreateObject("Shell.Application")
    launcher.ShellExecute browserPath, Chr$(34) & uri & "#" & anchor & Chr$(34), Me.Path, "open", 1
    Exit Sub

Failed:
    MsgBox "差分を開けませんでした。" & vbCrLf & Err.Description, vbExclamation
End Sub

Private Function FindEdge(ByVal fileSystem As Object) As String
    Dim root As Variant, candidate As String
    For Each root In Array(Environ$("ProgramFiles(x86)"), Environ$("ProgramW6432"), Environ$("ProgramFiles"), Environ$("LOCALAPPDATA"))
        If Len(root) > 0 Then
            candidate = fileSystem.BuildPath(CStr(root), "Microsoft\Edge\Application\msedge.exe")
            If fileSystem.FileExists(candidate) Then
                FindEdge = candidate
                Exit Function
            End If
        End If
    Next root
End Function
