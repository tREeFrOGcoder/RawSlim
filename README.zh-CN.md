# RawSlim

<img src="docs/icon.png" width="128" alt="图标：一张雨林照片，腰上围着卷尺">

把 iPhone 里的 RAW 照片换成看起来一样的 JPG 或 HEIC，大小通常只剩五分之一到十分之一。日期、时区、位置、收藏、隐藏、说明、关键词、评分和所在相簿都保留，连在相簿里排第几张都不变。

免费、开源，所有处理都在手机上完成。[English](README.md)

<img src="docs/screenshots/zh-Hans-1.png" width="32%" alt="App 列出 60 张 RAW 照片，共 1.75 GB">
<img src="docs/screenshots/zh-Hans-2.png" width="32%" alt="正在转换，60 张里完成了 27 张">
<img src="docs/screenshots/zh-Hans-3.png" width="32%" alt="60 张都转换并核对完，可以删原片了">

## 怎么用

1. **转换。** RawSlim 把成品放在每张原片后面，再逐项比对画面、尺寸和上面这些标签。建议先试 20 张，去「照片」里看看满不满意。
2. **腾空间。** 什么时候删原片由你决定。只有每一项都核对通过的才能删，系统每 1,000 张会再问你一次；删掉的会在「最近删除」里留 30 天，这期间没清空就能找回来。**iCloud 空间满了的话，系统会立刻删除，找不回来。**

**以后可能还要用 RAW 的话，先备份。** JPG 和 HEIC 是成品，后期能调整的余地小得多。

## 新照片是怎么来的

| 照片 | 用什么 | 跟原片比 |
|---|---|---|
| 修过，或相机裁过（16:9 等） | 手机已经渲染好的成品 | 像素完全一样 |
| 没修过，DNG 里有全尺寸 JPG | 拍照时相机自己出的那张 JPG | 几乎无损 |
| 没修过，DNG 里的 JPG 比较小 | 用 RAW 数据按相机的颜色冲洗，存成 HEIC | 看起来一样，细节都在 |
| 没修过，DNG 里没有 JPG | 由 iOS 冲洗 RAW 数据，存成 HEIC | 颜色可能略淡一点 |

这几种情况都保留 HDR。

## 哪些不动

- RAW+JPEG 成对的照片，它们本来就有成品
- 相机自己的 RAW 格式（ARW、CR3、NEF 等）；RawSlim 只处理 DNG，Apple ProRAW 就是 DNG
- 里面只有小图的 DNG，很多无人机、其他手机和其他相机 App 拍的是这样
- 原片在 iCloud、不在手机上的照片

## 用之前知道一下

- 在 Mac 的「照片」里加的标题会丢，iOS 不让 App 读取它。没在手机上修过的 DNG，里面 Lightroom 的色标和关键词层级也会丢，关键词本身会留下。
- 修过的照片换完以后，不能再复原到没修的样子。
- 「人物」要等系统在新照片里重新认一遍，你手动改过的名字带不过去。
- 新照片算「刚添加」，会排在「最近项目」最后；在图库里仍按拍摄日期排。
- 原片和新照片都在的时候，「照片」可能把它们列成重复项目。别在那里合并，它可能留下 RAW。
- 开着「iCloud 照片」时，删原片会在你所有设备上删掉。等新照片上传完再清空「最近删除」，在那之前它们只在这台手机上。
- 原片在 iCloud 共享图库里的话，其他人会失去这张照片：App 只能把新照片放进你自己的图库。
- 删完原片之前别卸载 App，也别换手机，它记着哪张新照片对应哪张原片。
- 如果 App 两次都在处理同一张照片时退出，RawSlim 就先不碰它，并告诉你是哪一张。你可以让它再试一次。

## 要求

iOS 27.3 或更新。更早的系统不让 App 读说明、关键词和时区，转换时会悄悄丢掉。

开着「优化 iPhone 储存空间」时，很多原片可能只在 iCloud 里，RawSlim 不会动它们。想一起转，就先到「设置 → App → 照片」选「下载并保留原片」，手机要放得下全部原片。

目前只在一台没开「iCloud 照片」的 iPhone 15 Pro Max 上用过。你开着的话，先转几张、看看结果再继续。iPhone 16 Pro 以后的机型能用 JPEG XL 压缩 ProRAW，还没有测过。读不懂里面的成品图，或者新照片没通过核对，RawSlim 都会留着原片不动；遇到了请[告诉我们](https://github.com/tREeFrOGcoder/RawSlim/issues)是哪款 iPhone。

## 安装

RawSlim 没有上架 App Store，要用 Mac 和 Xcode 27.3 或更新的版本自己装。免费的 Apple 账户就够，没有任何依赖。

1. 下载代码，打开 `RawSlim.xcodeproj`。
2. 选中 RawSlim 这个 target，在 Signing & Capabilities 里选你的 Team，并把 Bundle Identifier 改成你自己的，比如 `com.yourname.rawslim`。
3. 接上 iPhone，在「设置 → 隐私与安全性」里打开「开发者模式」。
4. 在 Xcode 窗口顶部选这台 iPhone，按 Run。第一次要去「设置 → 通用 → VPN 与设备管理」信任你自己的账户。

免费账户装的 App 能用 7 天。想让它一直能用，在项目文件夹里跑一次 `./install.sh`：它走 Wi-Fi 或插线把 App 装上，之后你的 Mac 会自己续；`./install.sh off` 可以关掉。只要不删 App、不改 Bundle Identifier，它就记得之前转到哪了。

## 参与开发

```bash
./tools/get_samples.sh    # 测试用的公共领域 DNG，85 MB
cd Core && swift test     # 在 Mac 上测转换
```

图库部分的测试在模拟器里跑（scheme 选 RawSlim），需要至少三张 ProRAW，放在 `TEST_RUNNER_RAWSLIM_SAMPLES` 指向的文件夹里。先给 App 完整的照片权限：`xcrun simctl privacy booted grant photos io.github.treefrogcoder.rawslim`。

代码怎么分工、踩过哪些坑，见 [docs/DESIGN.md](docs/DESIGN.md)。

## 帮助

有问题就[提 issue](https://github.com/tREeFrOGcoder/RawSlim/issues)。[隐私政策](PRIVACY.md) · [MIT 许可证](LICENSE)
