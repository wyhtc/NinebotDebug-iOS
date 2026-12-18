# android-track 分支：绕开 iOS 上游，直接跟进安卓端固件

## 这个分支解决什么问题

iOS 上游（`Jun28-CncU/NinebotDebug-iOS`）的固件更新节奏落后于安卓端
（`EVWD1337/NinebotDebug`，作者「恶世」）。主线 `main` 的版本号和固件清单都
以上游为准，所以安卓先上的固件要等上游跟进才能用。

`android-track` 分支把固件清单改成直接对齐安卓最新 Release，不等上游。

## 分支规则

| 项目 | main | android-track |
|---|---|---|
| 版本来源 | iOS 上游最新 Release | 安卓最新 Release |
| Release tag | `vX.Y.Z` | `android-vX.Y.Z` |
| AltStore 源 | 刷新 | **不刷新**（避免覆盖 main 的源） |
| 回写 main | 是 | **绝不回写** |
| 其它分支 | 只上传 artifact，不发 Release | — |

分支构建用独立 tag 发布，所以同一个 run 不会碰 main 的 Release 资产。
`sync-fork.yml` 的定时任务只在默认分支生效，不会把上游改动合进本分支。

## 跟进安卓新版本的操作

```bash
cd /home/user/v3work
git checkout android-track
git fetch up main -q          # 需要时把上游非固件改动合进来
git merge origin/main         # 可选：保持与主线同步

# 1. 看安卓最新版本
gh api repos/EVWD1337/NinebotDebug/releases/latest --jq '.tag_name, .body'

# 2. 下载目标固件（以 MZMIX2024 为例）
TAG=$(gh api repos/EVWD1337/NinebotDebug/releases/latest --jq .tag_name)
for f in <资源名>.bin; do
  curl -sSL -o /tmp/$f \
    "https://raw.githubusercontent.com/EVWD1337/NinebotDebug/$TAG/app/src/main/assets/$f"
done

# 3. 解密成 App 内置的 .fw（加密方向用仓库自带 C 实现反验）
COMMIT=   # 填步骤 1 里得到的 commit，用于固定下载源
python3 scripts/tea_decrypt.py /tmp/<资源名>.bin \
  Resources/Firmware/<资源名>.fw
cc -O2 -o /tmp/tea_encrypt scripts/tea_encrypt.c
/tmp/tea_encrypt Resources/Firmware/<资源名>.fw /tmp/back.bin
sha256sum /tmp/<资源名>.bin /tmp/back.bin      # 两个哈希必须一致

# 4. 更新 Sources/Model/FirmwareCatalog.swift 的 fileName / sha256 /
#    plainSha256 / size，再改 AppModel 与 RootView 里的按钮文案
sh scripts/preflight.sh                        # 必须 0 失败

# 5. 提交推送，构建自动起跑
git commit -am "fw: follow android <版本>"
git push origin android-track
```

解密脚本输出里会直接打印加密包和明文的 SHA-256，直接填进 catalog 即可。

## 当前进度：已跟进到安卓 v2.9.1

| 固件 | 文件 | 加密包 SHA-256 | 大小 |
|---|---|---|---|
| DIS 灯效 v14 TFT R4 | `DIS_v601_v4_Lighting_BLE_v14_Settings_TFT_R4_blueEncrypt` | `77c36de5…4fd5c` | 392,968 B |
| TFT 实用菜单 v19.4 | `TFT_Z019CYX25E8C8297_v341_practical_v19_4_blueEncrypt` | `f18b363b…bdd76` | 1,812,784 B |

这两个包在安卓端是**配套组合**：只刷其中一个，车辆设置菜单会通讯异常。
旧组合（DIS 灯效 v13 + TFT 功率面板 v17）的固件仍保留在 IPA 里，可回滚。

## 风险

- 安卓 README 明确写了：v19.4 + DIS v14 TFT R4 的配套测试只覆盖**模拟寄存器
  读写与回读确认**，**实车通讯尚未验证**。
- 本分支不经过 iOS 上游评审，固件与清单由本仓库自行保证一致性；每次出包前
  `scripts/preflight.sh` 会逐字节校验全部固件。
- 刷固件前先在 App 里跑协议自检、确认仪表供电稳定。
