# 萍苑通

萍乡学院校园服务应用：课表、成绩、考试安排查询，Material 3 Expressive 设计。

基于开源项目 [Icarus（伊卡洛斯）](https://github.com/OpenBond-Project/Icarus)（MIT 许可证，原作者 SKKK，原版对接湖南科技职业学院强智教务系统）适配萍乡学院教务系统。UI 与功能结构沿用原项目，教务服务层（`lib/services/jwxt_service.dart`）已重写为萍乡学院超星教务版，公开 API 与原版保持一致。

> 校训：厚德至善，励学笃行。

## 功能

- **首页**：今日课程、天气信息、快捷操作
- **课程表**：周视图、周次切换、课程详情、学期切换
- **成绩单**：按学期查看成绩、GPA 与学分统计
- **考试安排**：服务层已提供 `getExams()`（教务排考后可用）
- **个人中心**：学籍信息、主题设置（Material You 动态取色）、课程提醒、桌面小组件
- **学习通**：作业与签到相关功能沿用原项目

## 萍乡学院教务适配说明

教务系统为超星系统，入口 https://jw.pxu.edu.cn/admin/login ：

| 功能 | 接口 |
| --- | --- |
| 登录 | GET `/admin/login` 取 cookie 与 RSA 公钥（页面 JS 中 base64 DER，1024 bit）；POST 同地址，表单 `username` / RSA PKCS#1 v1.5 加密的 `password` / `jcaptchaCode`。验证码只在登录失败后需要，图片在 `/codegen/getCode`，自动登录会先空验证码尝试，失败后 OCR 识别重试，仍失败转手动输入 |
| 课表 | GET `/admin/xsd/pkgl/xskb/queryKbForXsd` 解析隐藏域 `xhid`/`xqdm`/`xnxq` 与姓名、学期选项；GET `/admin/xsd/pkgl/xskb/sdpkkbList` 返回 JSON，每门课占连续两小节（每小节一行），服务层合并为起止节次，周次取 `zcstr` |
| 成绩 | POST `/admin/xsd/xsdcjcx/xsdQueryXscjList?fxbz=0&gridtype=jqgrid`，分页拉取后按学期分组 |
| 考试 | POST `/admin/xsd/kcapcx/ajaxListxskc?sfxsd=1&gridtype=jqgrid` |

会话过期时自动重新登录后重试一次。账号密码仅保存在本机（沿用原项目的本地存储方式），请求直连学校教务系统，不经过第三方服务器。

## 快速开始

环境要求：Flutter SDK >= 3.9.2、Dart SDK >= 3.9.2、Android SDK（Android 开发）/ Xcode（iOS 开发，仅 macOS）。

```bash
flutter pub get
flutter run -d android   # 或 -d ios
flutter build apk --release
```

## 已知事项

- 成绩接口服务端固定每页返回 10 条，实测翻页参数不生效，成绩超过 10 条时目前只能取到前 10 条（已做去重防重复），待找到正确翻页方式后补全。

- 包名 / applicationId 暂保留原项目的 `uno.skkk.icarus`，避免牵连桌面小组件与更新通道；正式发布前如需更换请同步修改 AndroidManifest、widget 与 update service 中的通道名。
- 应用内更新检查仍指向原项目仓库，发布自有版本前请改 `lib/services/update_service.dart`。
- Logo 已定版并应用：深红底、金环、白色人字常青树、金星与书本（`assets/logo.png`），Android 各密度 mipmap/adaptive icon 前景、iOS AppIcon 与应用内 `assets/app_icon_foreground.png` 均已替换；其他候选图在 `docs/logo-candidates/`。
- 当前周次：教务系统未直接提供，优先使用用户设置的开学日期计算，否则按学期开始日期估算（秋季 9 月 1 日、春季 2 月 26 日），可在设置中校准。

## 许可证

MIT License。原项目版权归 SKKK 所有，见 [LICENSE](LICENSE)。
