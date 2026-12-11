# AnyRead

SwiftUI 阅读器，支持 iOS 18 / iPadOS 18 和 macOS 15 或更高版本。支持导入 TXT、EPUB、PDF、Markdown 和 RTF，离线阅读，以及通过 iCloud 在同一个 Apple 账户的设备间自动同步原文件、阅读位置和书签。

## 本地运行

打开 `AnyRead.xcodeproj`。Mac 选 `AnyRead-macOS`，iPhone 模拟器选 `AnyRead-iOS`，然后按 Run。默认使用本地书库。若要重新生成工程，运行 `xcodegen generate`。

## Mac 阅读

启动后进入书架，可批量导入书籍，按书名筛选和排序。右键书卡可收藏或移动到分类。双击书卡进入阅读页，点击「返回书架」或按 Command-[ 返回。单击正文或右上角的菜单按钮可打开阅读浮层，点击遮罩或按 Esc 收起。文本阅读支持目录、书签、全文搜索和排版设置。翻页模式支持自适应、单页和双页，可以用底部按钮或方向键翻页。

## iPhone 和 iPad 阅读

轻点正文打开阅读菜单，可回到书架、切换阅读模式、打开目录和搜索、标记书签或调整外观。轻点遮罩或关闭按钮收起菜单。翻页模式可以横向滑动、轻点页面边缘或使用底部翻页按钮。iOS 的文字划选使用系统长按菜单。

EPUB 按书内顺序显示章节、正文和常见格式的插图，并随字号重新排版。PDF 保留原页面，支持跳页、目录、书签和可选文字的搜索。扫描 PDF 可按页查看。Markdown 和 RTF 使用文本阅读布局。

## 启用 iCloud

1. 在 Apple Developer 注册你拥有的 App ID 和 iCloud 容器，为该 App ID 启用 CloudKit 和 iCloud Documents，关联容器。两个 target 使用同一 Team、Bundle ID 和 iCloud 容器。手动签名时，分别安装面向 iOS 和 macOS 的开发描述文件，并在本地配置中按 SDK 设置 `PROVISIONING_PROFILE_SPECIFIER`。
2. 新建 `Configuration/Local.xcconfig`，用实际标识替换下面的示例。

   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ANYREAD_CLOUD_CONTAINER[sdk=iphoneos*] = iCloud.com.anyread.reader
   ANYREAD_CLOUD_CONTAINER[sdk=macosx*] = iCloud.com.anyread.reader
   CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*] = AnyRead.entitlements
   CODE_SIGN_ENTITLEMENTS[sdk=macosx*] = AnyRead.entitlements
   ```

3. 若更换容器，也要修改 `Configuration/Info.plist` 中 `NSUbiquitousContainers` 的容器键。书架右键或长按书卡，选择「导出到 iCloud Drive」，可在 Finder 或 iOS 的「文件」中找到 AnyRead 文件夹。
4. 用相同 Apple 账户登录两台设备并启用 iCloud Drive。任一端导入图书后，另一端书架会自动出现书卡。打开书卡时会下载原文件，下载后可以离线继续读。阅读位置和书签自动同步，点击书架底部的 iCloud 状态可手动检查。
5. iCloud Drive 版会同步书架分类、书籍的分类归属和收藏，并在首次更新时迁移已有分类。书库同步数据位于 AnyRead 的私有目录，手动导出的原文件可在 Finder 或「文件」里查看。若使用只配置 CloudKit 的构建，需要在发布前把开发环境的 `Book`、`ReadingProgress` 和 `Bookmark` 记录类型部署到生产环境。

文本阅读的位置和书签使用书内的 UTF-16 偏移，PDF 使用页码。两端都更改进度时，采用时间较新的阅读记录。
