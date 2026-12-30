<div align="center">

<img src="assets/logo.png" width="120" alt="萍苑通 Logo" />

# 萍苑通

萍乡学院校园服务应用：课表、成绩、考试、学校应用，一处搞定。

Material 3 Expressive 设计 · Android

[**官网下载**](https://pingyuantong.pages.dev) · [**GitHub Releases**](https://github.com/xiaoxinproject/pingyuantong/releases/latest)

> 校训：厚德至善，励学笃行。

</div>

## 功能

- **教务课表**：萍乡学院超星教务系统（jw.pxu.edu.cn）直连，RSA 加密登录、验证码自动识别；周视图、周次/学期切换、课程详情
- **成绩与考试**：按学期查看成绩、GPA 与学分统计；考试安排查询
- **课表编辑**：本地二次修改课程（名称/教师/地点/周次/节次），刷新不丢失，可一键恢复默认
- **课程提醒**：单门课程开关提醒，可选提前 5/10/15/30/60 分钟，按周次排满整个学期
- **I萍院移动校园**：接入学校移动校园系统，学校应用 tab 提供应用中心、报修、意见通等入口，统一待办、图书馆借阅数一目了然
- **多账号管理**：教务、学习通、I萍院、乐校通 账号并行登录、独立会话，互不干扰
- **学习通**：作业与签到相关功能（沿用原项目）
- **快递取件码**：个人页入口，WebView 加载拼多多官方取件页查看取件码（基于开源项目 [handycode](https://github.com/xianhe51920/handycode) 原理，MIT）
- **图书馆选座**：首页天气下方入口，「我去图书馆」场馆列表（限定区域滑动）→ 二级座位图选座（初始完整显示全场馆、可缩放拖动）、常用座位一键预约、我的预约按状态操作（未签到可取消/蓝牙签到/二维码签到，已签到可暂留/退座，暂离中可回来继续使用）；微信扫码授权登录、凭证只存本机、登录保活续期（默认开，设置页可调间隔）与过期前提醒（协议参考开源项目 [IGoLibrary](https://github.com/EJianZQ/IGoLibrary)，MIT；仅供学习研究，请遵守图书馆规则，签到须本人在馆内现场操作）
- **宿舍水电**：首页图书馆选座与乐校通热水之间入口，完美校园智能水电查询（学校代码 2468 预填、账号默认学号可改 outid，配置跟随当前账号隔离）；绑定房间多间切换、水/电多表余量与状态、近 7/30 天每日用电柱状图与本月累计、低电量阈值提醒与本地通知、离线缓存（只查询不充值；接口形态参考公开文档与开源实现）
- **乐校通热水**：首页宿舍水电卡片下方入口，设置页「乐校通账号」登录（手机号+密码+图片验证码，配置跟随当前账号隔离）；选宿舍常用设备后一键开/关阀，蓝牙机走 BLE 握手+服务器令牌、4G 机走服务器下发，方式可手动切换；开阀记录持久化，重启后仍可关阀结算（协议参考开源项目 [dorm-hotwater](https://github.com/wjhwjhnb/dorm-hotwater)，MIT；仅操作本人账号设备，用水按乐校通正常计费）
- **天气**：默认萍乡市安源区（Open-Meteo 数据源）
- **个性化**：Material You 动态取色、主题设置、桌面小组件

账号密码仅保存在本机，请求直连学校系统，不经过第三方服务器。

## 下载

- 官网：https://pingyuantong.pages.dev （版本实时同步 GitHub 最新 Release）
- GitHub：[Releases 最新版](https://github.com/xiaoxinproject/pingyuantong/releases/latest)

应用内支持检查更新，更新渠道指向本仓库。

## 构建

环境：Flutter 3.35.7（CI 固定版本）、JDK 17、Android SDK。

```bash
flutter pub get
flutter run -d android
flutter build apk --release --target-platform android-arm64
```

推送到 `main` 分支会自动触发 GitHub Actions 构建 arm64 APK 并发布到 Releases。

## 教务适配说明

教务系统为超星系统，入口 https://jw.pxu.edu.cn/admin/login ：

| 功能 | 接口 |
| --- | --- |
| 登录 | GET `/admin/login` 取 cookie 与 RSA 公钥（页面 JS 中 base64 DER，1024 bit）；POST 同地址，表单 `username` / RSA PKCS#1 v1.5 加密的 `password` / `jcaptchaCode`。验证码只在登录失败后需要，图片在 `/codegen/getCode`，自动登录先空验证码尝试，失败后 OCR 识别重试，仍失败转手动输入 |
| 课表 | GET `/admin/xsd/pkgl/xskb/queryKbForXsd` 解析隐藏域 `xhid`/`xqdm`/`xnxq` 与姓名、学期选项；GET `/admin/xsd/pkgl/xskb/sdpkkbList` 返回 JSON，服务层合并连续节次 |
| 成绩 | POST `/admin/xsd/xsdcjcx/xsdQueryXscjList?fxbz=0&gridtype=jqgrid`，分页拉取后按学期分组 |
| 考试 | POST `/admin/xsd/kcapcx/ajaxListxskc?sfxsd=1&gridtype=jqgrid` |

会话过期时自动重新登录后重试一次。当前周次优先使用用户设置的开学日期计算，否则按学期开始日期估算，可在设置中校准。

## 关于
- 反馈：提交 [GitHub Issues](https://github.com/xiaoxinproject/pingyuantong/issues)
- 支持：应用内「支持我」页面（微信 / 支付宝）

## 致谢与许可证

基于开源项目 [Icarus（伊卡洛斯）](https://github.com/OpenBond-Project/Icarus) 适配萍乡学院教务与移动校园系统，UI 框架与学习通等功能沿用原项目。

MIT License，见 [LICENSE](LICENSE)。原项目版权归其作者所有。
