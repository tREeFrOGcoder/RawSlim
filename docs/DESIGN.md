# RawSlim 设计说明

把 iPhone 图库里的 RAW（DNG）照片换成看起来一样的 JPG/HEIC，腾出空间；拍摄时间、时区、定位、收藏、隐藏、说明文字、所在相簿及位置都保留。

## 不能破的规矩
1. 先新建、再核对、最后才删。没有核对通过的照片，原片不许删。
2. 删除只在用户自己点了按钮、并在系统弹窗里确认之后发生；删掉的先进「最近删除」。
3. 全程在手机上完成，不联网。
4. 任何一步失败都只影响那一张：记下原因、保留原片、继续下一张。
5. 标签以「此刻」为准：轮到一张时重新读原片的标签（扫描可能是几小时前的）；删除前再查一遍，核对之后又被动过的原片不删。

## 每张照片用哪份画面（按顺序选）
| 情况 | 用什么 | 画质 |
|---|---|---|
| 修过，或相机自动裁过（16:9 等） | 手机自己渲染好的全尺寸成品，只补它缺的元数据（时区、镜头、有时缺定位） | 画面数据不变 |
| 没修过，DNG 里嵌着全尺寸 JPG | 相机拍照时自己出的那张 JPG，挂上 DNG 里的 HDR 信息 | 近似无损 |
| 没修过，嵌的 JPG 偏小 | 系统 RAW 引擎渲染出全尺寸，再照着内嵌小图校正，存成 HEIC | 质量 0.9；小图里看得到的（明暗、颜色、锐度）都跟小图一样，更细的纹理来自 RAW |
| 没修过，没有嵌 JPG，或形状跟 RAW 不一样 | 系统 RAW 引擎直接渲染，存成 HEIC | 质量 0.9，颜色可能比平时看到的略淡 |
| 没修过，嵌的 JPG 宽度不到 RAW 的三分之一 | 不转 | 小图放大四五倍去校正，物体边缘会有光晕。ProRAW 最小是 3000 对 8064（37%） |

里面有更大的成品图、但不是认识的那种 JPEG 时也不转：否则会悄悄换成 RAW 引擎的颜色，核对也发现不了。

只处理 DNG，而且这张照片除了 DNG 没有别的能看能听的内容：RAW+JPEG 成对的不动（不管哪张是原片），带视频或声音的也不动，删原片会连它们一起删掉。系统以后新加的种类也一样：是图片、视频、声音就不动，是修图的记录就没关系。原片只在 iCloud 的也不动。

## 结构
- `Core/`：不依赖图库的部分，Mac 和 iPhone 都能跑，有测试
  - `TIFF` 读 DNG 的目录结构；`EmbeddedPreview` 从里面原样取出内嵌 JPG
  - `PhotoFacts` 读一个文件的时间 / 时区 / 定位 / 镜头 / 尺寸 / HDR 和其他 EXIF，并比较两份差在哪
  - `Converter` 按上表出图
  - `Look` 让 RAW 渲染的图跟相机小图观感一致
  - `ImageCompare` 两张图缩小后比平均差，再一块一块比，防止出黑图、花图、缺一块的图
  - `AssetFacts` 图库一侧的信息（收藏、隐藏、相簿……）和比较
  - `ExifOffsets` 自己从 DNG 里读时区
  - `Journal` 逐行追加的进度记录，中断后能接着跑
  - `Choices` 试转挑哪些、哪些原片允许删、中断后每张接着做什么
  - `Answer` 图库接口迟迟不回应时放弃这一张，不让整批卡住
- `App/`：iPhone 界面和图库读写（PhotoKit）
- `App/AppIcon.icon`：图标，卷尺给照片量腰围。用 Xcode 自带的 Icon Composer 打开就能改，里面是几张 SVG
- `tools/verify_library.py`：不经过 App，直接拿图库自己的数据库逐张比原片和新照片（Mac 上跑，只读）
- `RawSlim.xcodeproj` 是脚本生成的，直接用就行

## 每张照片的状态
`started`（开始转）→ `created`（新照片已进图库、还没核对）→ `verified`（逐项核对通过）→ `deleted`（原片已删）。核对不过是 `failed`；不合格的新照片被移除后是 `undone`，可以重转。
停在 `started` 或 `created`、又没写原因，说明 App 在做这张时退出了（崩溃、内存不够、卡死后被关掉）。这样的照片下次排到最后、一张一张做，开始前先记成 `failed`；再退出一次就不主动碰它了，否则每次都卡在同一张。退出也可能跟照片无关（用户自己关掉、系统在后台收回内存），所以界面上留了「再试一次」。
等不到图库回应时，如果新照片已经建了，就停在 `created` 并写上原因，下次再核对：多半是 App 在后台被暂停，不能算它不合格，也不算退出。
每张照片任何时候都要在「待转」「已转」「没转成」里至少一处看得到，不然它就悄悄漏掉了（`noPhotoDropsOutOfEveryList` 守着）。
只有 `verified`、而且原片和新照片此刻都在图库里，原片才允许删。反过来，不合格的新照片只有在原片还在时才允许移除，否则它就是唯一一份。因为「嵌的图太小」没转的照片不会再试，除非后来修过（修过就有成品可用）。动手之前先记下原片的修改时间（`originalModified`，精确值）；核对完、删除前各比一次，只要不相等、或进了新照片不在的相簿，就改成 `failed`（changed since），移除新照片重转。转换本身不会改动这个时间（真机 20 张、模拟器都验证过）。比的是相等而不是先后，因为改动可能来自另一台时钟不准的设备。
1.0 的旧记录没有这个值。1.0 的规则漏掉了一些问题（缺一块的图、已经去掉又跟着回来的定位），所以它核对过、还没删原片的都要重新核对，通过了才能删。
标签跟原片不一样时，只有刚建好的新照片会自动改过来，那是文件带来的差别。隔了一次运行再核对的只报告、不改：差别可能是用户这期间写在新照片上的。

画面怎么核对：新照片先跟图库显示的原片比（平均差 ≤ 12）；对不上、而且原片没修过，再跟 DNG 里相机自己的图比（≤ 4）。修过的照片没有第二次机会，否则丢了修图也会算通过。图库显示的是彩色、新照片却是黑白的也不算通过：相机设成黑白时，DNG 里嵌的是黑白图，RAW 里还有颜色。几乎全黑的照片本来就剩不下多少颜色，要按它自己的亮度算，不能当成黑白。
平均差看不出缺了一块：5% 的画面变黑，平均差还在 12 以内。所以把画面分成约一百块，每块的差都不能超过 20，也不能超过这一块亮度的一半左右（不然夜景变全黑也能通过）。实测好的新照片最差的一块是 4.9，缺一块的至少 36。
图库里去掉了、文件里还在的东西不能跟着回来：定位、说明、关键词都按图库的来，核对时多出来也算不对。

## 踩过的坑
- ImageIO 读 DNG 时不给 EXIF 的三个时区字段，直接用它转换会丢时区。
- 问一个 DNG 多大，Mac 上答的是 RAW 的尺寸，**iOS 上答的是内嵌预览的尺寸**。预览偏小时会误用小图，所以尺寸自己从 TIFF 里读。
- DNG 的 HDR 信息会同时以苹果格式和 ISO 格式给出，iOS 拒绝把两份写进同一张图；只写苹果那份。
- 给现成的 JPG/HEIC 补元数据时，不能用小数改写已有的值（f/1.78 会变成 f/1），只能把整个标签搬过去。
- 渲染 4800 万像素要约 2 GB 内存，三张一起是 4 GB 多，所以渲染一次只做一张。排队不能用锁：RAW 引擎自己也要一个 Swift 线程，等的照片把线程占满就互相等死，所以用队列。
- RAW 引擎的默认观感比相机成片淡一点。校正公式是「RAW 图 + 放大（相机小图 − 缩小的 RAW 图）」。Core Image 会把「缩小再放大」合并抵消，结果只剩相机小图、RAW 细节全丢，**而且看上去更好**；要用 `insertingIntermediate` 隔开（LookTests 守着）。它相加时还会截掉负数，所以每一步都留在 0–1 之间。
- 手机显示没修过的 DNG 时，用的可能是 RAW 引擎的淡色版。昏暗的照片里它跟相机成片能差到 14，比新照片离相机成片（1 左右）远得多，只拿它核对会误报。模拟器显示的是相机的图，重现不了。
- 在国内拍的照片，图库里 `ZLATITUDE/ZLONGITUDE` 是 iOS 另算的地图偏移坐标（差约 500 米），真实定位在 `ZLOCATIONDATA`。PhotoKit 给的是真实定位；从数据库核对时要比后者。偏移坐标由系统自己填，新照片刚生成时没有。
- 没有对应 build setting 的 Info.plist 键（如 `UIFileSharingEnabled`）写成 `INFOPLIST_KEY_…` 会被静默忽略。
- 「已隐藏」相簿上锁时（设置 → App → 照片 → 相簿 → 使用面容 ID），所有 App 都看不到隐藏的照片。
- 手机自己渲染的成品不带时区，少数连 EXIF 都没有。作者、标题、版权、关键词这些也不带，从 DNG 里补，哪怕它的相机信息已经齐了。
- ImageIO 不认识的标签组（比如 Lightroom 的 `lr`）要先登记命名空间才写得进去。不登记的话 `CGImageMetadataSetTagWithPath` 只返回 false，不报错。
- 坏掉的 DNG 会写着不可能的尺寸，直接相乘会溢出、整个 App 退出。读文件的代码用随机改坏的 DNG 试过十几万次。
- 非 ProRAW 的 DNG 带着只描述传感器和接收器的标签（`CFAPattern`、`ProcessingMethod`、不合规的 `ImageUniqueID`），写不进成品，也不该算丢失。
- 同一张 DNG，RAW 引擎在 iOS 和 Mac 上可能给出不同尺寸。徕卡 M10：DNG 写的是 5976×3984，Mac 照给；iOS 套用自带的相机资料，裁成 5952×3968，核对「尺寸」通不过，原片留着不转。Mac 上的结果不能代替 iOS 的。
- iOS 27.3 之前没有接口读时区（27 之前连说明、关键词、评分都读不到），丢了也发现不了，所以最低要求定在 27.3。
- 没有公开接口能看出照片在不在 iCloud 共享图库里，也不能往里面加照片。删原片前只能用文字提醒。
- 图标文件最多 4 个图层组：Icon Composer 的 `ictool` 多了也照画，Xcode 编译时才拒绝。`ictool` 导出的图是 Display P3，拼图前先转 sRGB，否则颜色发灰。

## 测试
```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
tools/get_samples.sh                                 # 其他手机和相机的公开样片，放进 Samples/
export RAWSLIM_SAMPLES=装着几张 ProRAW 的文件夹       # 不设就跳过要用真实 ProRAW 的测试
(cd Core && swift test)                              # 转换部分，Mac

export TEST_RUNNER_RAWSLIM_SAMPLES=$RAWSLIM_SAMPLES   # 传进模拟器要加这个前缀
D="platform=iOS Simulator,id=<模拟器>"
(cd Core && xcodebuild test -scheme RawSlimCore -destination "$D")            # 转换部分，iOS：两边系统行为不一样，都要跑
xcodebuild test -project RawSlim.xcodeproj -scheme RawSlim -destination "$D"   # 图库读写 + 点界面删原片
```
- 用一个专门的空模拟器：图库测试会往里加照片、建相簿，界面测试会删掉里面所有 RAW 原片。
- 先给权限、解开隐藏相簿：
  `xcrun simctl privacy <模拟器> grant photos io.github.treefrogcoder.rawslim`；
  `xcrun simctl spawn <模拟器> defaults write com.apple.mobileslideshow ContentPrivacyEnabled -bool false`
- 界面截图：设 `TEST_RUNNER_RAWSLIM_SCREENSHOTS=1`，只跑 `RawSlimUITests/Screenshots`，中英文各拍三张。
- 核对一次真实的转换：
  `tools/verify_library.py --journal journal.jsonl --before 删之前的Photos.sqlite --after 现在的Photos.sqlite`

## 装到手机
免费的 Apple ID 就行。先在 Xcode → Settings → Apple Accounts 登录，手机打开 Developer Mode，然后：
```sh
xcodebuild build -project RawSlim.xcodeproj -scheme RawSlim -configuration Release -destination "id=<手机编号>" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM=<团队编号> -derivedDataPath <编译目录>
xcrun devicectl device install app --device <手机编号> <编译目录>/Build/Products/Release-iphoneos/RawSlim.app
```
- 团队编号：在 Xcode 里打开过一次工程之后，`defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier` 里的 `teamID`。别写进工程文件。
- 第一次要在手机上信任：Settings → General → VPN & Device Management。
- 免费签名 7 天到期，到期后同样再装一遍，App 里的进度记录还在（别先删 App）。

## 已知做不到的
- 在 Mac 的「照片」里加的标题：iOS 没有接口能读，丢了也发现不了，所以删除前的提示和 README 里都写明。
- 没修过的 DNG 里 Lightroom 的色标（`xmp:Label`）和关键词层级：ImageIO 写成品时只认几组固定的字段，带不过去。
- 「人物」里手动起的名字、照片的添加日期：苹果没有开放写入接口。人物要等系统重新识别；按「最近添加」排序时，新照片会排在最后。
- 编辑过的照片换完以后不能再「复原」到没编辑的样子（原片在备份里）。
- 画面缺的是很窄的一条时，核对看不出来：暗的照片最多到画面高度的 6%，亮的约 1%。

## 用的时候注意
- 转完、还没删原片的这段时间，「照片」的「重复项目」里可能会列出原片和新照片。别在那里点合并：它可能留下 DNG、丢掉新照片。
- iCloud 空间满了的话，删掉的照片不进「最近删除」，立刻就没（苹果支持文档 108922）。
- 手机快满时要分几轮：转到剩 1.5 GB 会自动停，删掉核对过的原片、清空「最近删除」，再接着转。

## 真机上确认过的（iPhone 15 Pro Max，iOS 27.3.1）
- 每分钟约 200 张，几千张连着转没有崩溃；大小变成原来的一成左右。每批删 1,000 张、其中很多是 48MP，没有卡住。
- 转完后从 Mac 上独立核对：图库标签、文件里的 EXIF、HDR 参数全部一致，没有一张丢失。RAW 引擎渲染的跟相机成片平均差 1.0，最大 2.8。
- 一张一张问「是不是 RAW」要 4–5 毫秒，几万张就是几分钟。现在只看系统的 RAW 相簿，模拟器里两种办法找到的完全一样。
- 长曝光照片在「照片」信息里显示的快门时间会变（图库对 JPG 按总曝光算），文件里的数值没变。

## 还要在真机上确认的
- 其他 iPhone 机型，尤其是 iPhone 16 Pro 以后用 JPEG XL 压缩的 ProRAW。Adobe 的 JPEG XL 样片能解码；苹果这种里面的成品图是什么格式、多大，还没见过实物
- 开着 iCloud 照片、原片不在手机上时，是不是每张都报 `networkAccessRequired`；在另一台设备上改过的照片，同步过来后修改时间是不是一定会变
- App 切到后台的那几秒里，RAW 引擎渲染会不会出黑块（iOS 不让后台的 App 用图形芯片）。核对拦得住，但没在真机上见过
