# PyInstaller directory build; never include configuration, logs or attachments.
from pathlib import Path
from PyInstaller.utils.hooks import collect_data_files, collect_submodules, collect_dynamic_libs
root=Path(SPECPATH).parents[1]
datas=[(str(root/'remote.html'),'.'),(str(root/'voice_tidy_prompt.txt'),'.'),
       (str(root/'static'),'static'),(str(root/'desktop_ui'),'desktop_ui'),
       (str(root/'windows-version.json'),'.'),(str(root/'windows-release-notes.json'),'.'),(str(root/'build/windows-build.json'),'.'),(str(root/'build/AgentRemote.Chrome.dll'),'.')]
datas+=collect_data_files('webview')
datas+=collect_data_files('pypinyin', includes=['*.json'])
hidden=collect_submodules('comtypes',filter=lambda name:'.test' not in name)+collect_submodules('win32com',filter=lambda name:'.test' not in name)
hidden+=collect_submodules('pypinyin')
# Agents are loaded by name from registry.py, so PyInstaller's static analysis
# cannot see them. Collect the package, but never the test-only assistant.
hidden+=collect_submodules('agents',filter=lambda name:name!='agents.testing')
hidden+=['claude_sdk','claude_headless','console_layout']
# cryptography is in .venv for the relay's tests. Only the relay and publish.py use it; this program checks update signatures
# with Windows' own CNG, and PyInstaller would otherwise follow the optional imports in relay_push and webview (10 MB).
a=Analysis([str(root/'relay_desktop.py')],pathex=[str(root)],binaries=collect_dynamic_libs('uiautomation'),datas=datas,
    hiddenimports=hidden,excludes=['pytest','playwright','IPython','matplotlib','numpy','pandas','cryptography'],
    noarchive=False)
pyz=PYZ(a.pure)
exe=EXE(pyz,a.scripts,[],exclude_binaries=True,name='AgentRemote',debug=False,
    bootloader_ignore_signals=False,strip=False,upx=False,console=False,
    manifest=str(root/'deploy/windows/AgentRemote.manifest'),icon=str(root/'static/app.ico'))
coll=COLLECT(exe,a.binaries,a.datas,strip=False,upx=False,name='AgentRemote')
