# CLAUDE.md

comtool：讓 Claude 透過 MCP（`comtool_mcp.py`）操作使用者 Windows 上的 COM port、傳檔到 TFTP、經 NIC2 存取 DUT 網路；
命令列工具只是輔助，不為人手動操作另外設計功能。設計、架構與限制見 [README.md](README.md)，安裝見 [INSTALL.md](INSTALL.md)；
協定與實作細節寫在各檔開頭的 docstring／註解，改程式前先讀。

## 規則

- 只用 Python 標準函式庫與 Windows 內建的 PowerShell 5.1／OpenSSH，不引入第三方套件；`comd.py`、`comhub.py`、`hubclient.py` 要能在 Linux 與 Windows 原生 Python 執行。
- `.ps1` 維持純 ASCII；`comtool_mcp.py` 的 stdout 只能輸出 JSON-RPC 訊息（除錯用 `log()`）。
- README 是設計文件，改動前在計畫中列出、經使用者同意；改行為、參數或預設值時同步 README 與 INSTALL（使用者手動的步驟標「👤」）。
- 改一邊要查另一邊：`bridge.ps1`↔`comd.py`、`comhub.py`↔`hubclient.py`（協定）、`netbridge.ps1`↔`comhub.NetBridge`、三份 telnet 過濾（comd、comsend、comtool_mcp）。預設值重複寫在多處，改之前先 grep。
- `comhub.ini` 是個人設定，不要 commit。
- 改程式後的驗證方式與注意事項見 README「開發與驗證」，測試前先讀。

## 實體設備

- 開啟前確認設備與 baud；送 `logout` 前確認停在提示字元；帳密不寫進 repo、不放命令列（見 README「HTTPS 與登入」）。
