# LiteInstaller（本地安装器）

基于 [iPadn](https://github.com/mengangs/ipadn)（作者 mengangs，GPL-2.0）精简的
本地 IPA 安装器，只保留安装功能：商店搜索/下载、账号登录、TestFlight 等全部移除。

- 选本地 IPA 文件（文件选择器，或从其他 App 分享导入），显示应用名/版本/Bundle ID
- 通过本地回环 VPN（LocalDevVPN）+ 远程配对文件，连设备自身的安装服务安装，
  系统保留 App Store 购买记录并原地覆盖更新
- 配对文件：导入已有远程配对文件，或 iOS 27 上在本机生成
  （设置 › 隐私与安全性 › 开发者模式）
- 安装进度（连接/传输/系统安装）与结果、取消

安装核心 `iPadn-iOS/NativeInstall`（Rust + idevice，MIT）原样复用，未改逻辑。
Swift 侧 `NativeInstaller.swift` / `OnDevicePairing.swift` 改编自 iPadn 同名文件。

## 构建

GitHub Actions：`.github/workflows/lite-installer.yml`（lite-installer 分支）。
本地 macOS：`bash LiteInstaller/build.sh`，产物为未签名 IPA，需自行签名。

## 许可证

GPL-2.0-or-later，与 iPadn 相同。idevice 部分为 MIT，见包内 `idevice-MIT.txt`。
