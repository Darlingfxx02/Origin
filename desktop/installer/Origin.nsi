Unicode true
!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"
!include "WordFunc.nsh"
!include "FileFunc.nsh"
!define APPKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\app.origin.spotifyimport"
!define VERSION4 "${VERSION}.0"
Name "Origin"
OutFile "..\dist\Origin-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\Origin Music"
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID lzma
ShowInstDetails nevershow
ShowUninstDetails nevershow
BrandingText "Origin ${VERSION}"
VIProductVersion "${VERSION4}"
VIAddVersionKey /LANG=1049 "CompanyName" "Darlingfxx02"
VIAddVersionKey /LANG=1049 "FileDescription" "Установка Origin"
VIAddVersionKey /LANG=1049 "ProductName" "Origin"
VIAddVersionKey /LANG=1049 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "FileVersion" "${VERSION4}"
VIAddVersionKey /LANG=1049 "LegalCopyright" "Darlingfxx02"
!define MUI_ICON "..\..\windows\Origin.ico"
!define MUI_UNICON "..\..\windows\Origin.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "Wizard.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "Wizard.bmp"
!define MUI_WELCOMEPAGE_TITLE "Установка Origin"
!define MUI_WELCOMEPAGE_TEXT "Origin помогает найти оригинальные версии треков и добавить их в Spotify.$\r$\n$\r$\nПриложение установится для вашей учётной записи. Открыть его можно будет из меню «Пуск».$\r$\n$\r$\nЕсли Origin уже открыт, закройте его перед установкой."
!define MUI_WELCOMEPAGE_BUTTON "Установить"
!define MUI_FINISHPAGE_TITLE "Origin установлен"
!define MUI_FINISHPAGE_TEXT "Приложение доступно в меню «Пуск». Origin сам проверит наличие обновлений при запуске."
!define MUI_FINISHPAGE_RUN "$INSTDIR\Origin.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Открыть Origin"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Russian"

Function .onInit
  ${IfNot} ${RunningX64}
  ${OrIfNot} ${AtLeastWin10}
    MessageBox MB_OK|MB_ICONSTOP "Нужна Windows 10 или новее, x64." /SD IDOK
    Abort
  ${EndIf}
  SetRegView 64
  ReadRegDWORD $0 HKLM "SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" "Release"
  ${If} $0 < 528040
    MessageBox MB_OK|MB_ICONSTOP "Для Origin нужен .NET Framework 4.8. Установите его через Центр обновления Windows." /SD IDOK
    Abort
  ${EndIf}
  SetShellVarContext current
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Origin Music"
  ReadRegStr $0 HKCU "${APPKEY}" "InstallLocation"
  ${If} $0 != "$INSTDIR"
  ${AndIf} ${FileExists} "$INSTDIR\*.*"
    MessageBox MB_ICONSTOP|MB_OK "Папка Origin уже занята. Проверьте её перед установкой." /SD IDOK
    Abort
  ${EndIf}
  ${If} ${FileExists} "$INSTDIR\Origin.exe"
    ${GetFileVersion} "$INSTDIR\Origin.exe" $1
    ${VersionCompare} "$1" "${VERSION4}" $2
    ${If} $2 == 1
      MessageBox MB_ICONSTOP|MB_OK "На компьютере уже есть более новая версия Origin." /SD IDOK
      Abort
    ${EndIf}
  ${EndIf}
FunctionEnd

Section
  ClearErrors
  SetOutPath "$INSTDIR"
  SetOverwrite on
  File /oname=Origin.exe "..\dist\Origin-Windows.exe"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateDirectory "$SMPROGRAMS\Origin Music"
  CreateShortCut "$SMPROGRAMS\Origin Music\Origin.lnk" "$INSTDIR\Origin.exe"
  WriteRegStr HKCU "${APPKEY}" "DisplayName" "Origin"
  WriteRegStr HKCU "${APPKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${APPKEY}" "DisplayIcon" "$INSTDIR\Origin.exe"
  WriteRegStr HKCU "${APPKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${APPKEY}" "Publisher" "Darlingfxx02"
  WriteRegStr HKCU "${APPKEY}" "URLInfoAbout" "https://origin.darlingfxx.art/"
  WriteRegStr HKCU "${APPKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${APPKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKCU "${APPKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${APPKEY}" "NoRepair" 1
  ${If} ${Errors}
    MessageBox MB_OK|MB_ICONSTOP "Не удалось завершить установку. Закройте Origin и повторите попытку." /SD IDOK
    Abort
  ${EndIf}
SectionEnd

Function un.onInit
  SetRegView 64
  SetShellVarContext current
  ReadRegStr $0 HKCU "${APPKEY}" "InstallLocation"
  ${If} $INSTDIR != "$LOCALAPPDATA\Programs\Origin Music"
  ${OrIf} $INSTDIR != $0
    Abort
  ${EndIf}
FunctionEnd

Section "Uninstall"
  ClearErrors
  Delete "$INSTDIR\Origin.exe"
  ${If} ${Errors}
    MessageBox MB_OK|MB_ICONSTOP "Сначала закройте Origin, затем повторите удаление." /SD IDOK
    Abort
  ${EndIf}
  Delete "$SMPROGRAMS\Origin Music\Origin.lnk"
  RMDir "$SMPROGRAMS\Origin Music"
  DeleteRegKey HKCU "${APPKEY}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
