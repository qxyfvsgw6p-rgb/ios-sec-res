// WQKnownNames.m
// Built-in identifier -> display name + search keywords for WQFileBrowser.
//
// Attribution and license:
//   * The Apple app/service list is adapted from WQFiles' wq_builtin_names()
//     in WQLaunchServices.m, Copyright (C) 2026 Taj C (forcequit), GPL-3.0.
//     WQFiles keeps that table because LaunchServices refuses third-party apps
//     on iOS 27.x (OSStatus -54); WQFileBrowser does the same.
//   * The LaunchServices + AppNames fallback approach is inspired by
//     Regitela's AppNames helper (ichitaso, GPL-3.0).
//   * This file is part of WQFileBrowser (GPL-3.0); see LICENSE.
//
// Every row is {identifier, display name, comma-separated keywords}. The name,
// the identifier and its last dot component are added to the keyword list
// automatically, so rows only need the English aliases, Chinese aliases and
// related search terms. Rows are grouped by category and must not repeat an
// identifier; a small Python check validates that before release.
//
// Group containers resolve through the stripped suffix: `group.` and
// `systemgroup.` prefixes are removed and the suffix (or its longest known
// parent identifier) is looked up. That covers e.g.
//   group.com.apple.notes                     -> com.apple.notes -> Notes
//   systemgroup.com.apple.mobilegestaltcache  -> com.apple.mobilegestaltcache
//   group.com.tencent.xin                     -> com.tencent.xin -> WeChat
//   group.com.tencent.xin.ShareExtension      -> com.tencent.xin -> WeChat
//   group.AsheKube.a-Shell                    -> AsheKube.a-Shell -> a-Shell
// Some keys below are therefore App Group / system-group suffixes rather than
// App Store bundle identifiers; those are commented as "group alias".

#import "WQKnownNames.h"
#import <dispatch/dispatch.h>

static NSDictionary<NSString *, NSString *> *gKnownNames = nil;
static NSDictionary<NSString *, NSArray<NSString *> *> *gKnownKeywords = nil;

static void WQBuildKnownNames(void) {
    // Grouped only for readability; order does not matter because lookups use
    // dictionaries. Keep identifiers unique and keywords free of ASCII commas.
    NSArray<NSArray<NSString *> *> *rows = @[
        // ---- Apple apps and services (adapted from WQFiles) ----------------
        @[@"com.apple.AppStore", @"App Store", @"应用商店,AppStore,appstore,商店,应用,下载,apple,苹果,软件商店,更新,apple store"],
        @[@"com.apple.mobilesafari", @"Safari", @"浏览器,Safari浏览器,safari,web,网页,上网,浏览,apple,苹果"],
        @[@"com.apple.weather", @"Weather", @"天气,weather,气象,气温,预报,apple,苹果"],
        @[@"com.apple.news", @"News", @"新闻,news,资讯,apple news,apple,苹果"],
        @[@"com.apple.stocks", @"Stocks", @"股市,股票,stocks,stock,行情,财经,apple,苹果"],
        @[@"com.apple.mobilemail", @"Mail", @"邮件,邮箱,mail,email,收件箱,apple mail,apple,苹果"],
        @[@"com.apple.MobileSMS", @"Messages", @"信息,短信,消息,messages,imessage,sms,聊天,apple,苹果"],
        @[@"com.apple.mobilephone", @"Phone", @"电话,phone,通话,拨号,apple,苹果"],
        @[@"com.apple.mobileslideshow", @"Photos", @"照片,相册,photos,photo,图库,图片,apple,苹果"],
        @[@"com.apple.Photos", @"Photos", @"照片,相册,photos,photo,图库,图片,apple,苹果"],
        @[@"com.apple.camera", @"Camera", @"相机,camera,拍照,摄影,拍摄,apple,苹果"],
        @[@"com.apple.mobilecal", @"Calendar", @"日历,calendar,日程,行程,apple,苹果"],
        @[@"com.apple.mobilenotes", @"Notes", @"备忘录,notes,note,笔记,记录,apple,苹果"],
        @[@"com.apple.notes", @"Notes", @"备忘录,notes,note,笔记,记录,apple,苹果,笔记组,group,共享"],
        @[@"com.apple.reminders", @"Reminders", @"提醒事项,reminders,reminder,待办,清单,apple,苹果"],
        @[@"com.apple.Maps", @"Maps", @"地图,maps,map,导航,apple,苹果"],
        @[@"com.apple.Music", @"Music", @"音乐,music,apple music,听歌,歌曲,apple,苹果"],
        @[@"com.apple.tv", @"TV", @"视频,tv,apple tv,电视,影视,apple,苹果"],
        @[@"com.apple.podcasts", @"Podcasts", @"播客,podcasts,podcast,音频,apple,苹果"],
        @[@"com.apple.iBooks", @"Books", @"图书,books,book,阅读,电子书,apple books,apple,苹果"],
        @[@"com.apple.books", @"Books", @"图书,books,book,阅读,电子书,apple books,apple,苹果,group"], // group alias
        @[@"com.apple.Health", @"Health", @"健康,health,健身,健康数据,apple,苹果"],
        @[@"com.apple.health", @"Health", @"健康,health,健身,健康数据,apple,苹果,group"], // group alias
        @[@"com.apple.Passbook", @"Wallet", @"钱包,wallet,passbook,卡包,apple pay,apple,苹果,支付"],
        @[@"com.apple.Preferences", @"Settings", @"设置,settings,系统设置,preferences,配置,apple,苹果"],
        @[@"com.apple.mobiletimer", @"Clock", @"时钟,clock,闹钟,计时器,秒表,时间,apple,苹果"],
        @[@"com.apple.calculator", @"Calculator", @"计算器,calculator,calc,算术,apple,苹果"],
        @[@"com.apple.compass", @"Compass", @"指南针,compass,方向,罗盘,apple,苹果"],
        @[@"com.apple.VoiceMemos", @"Voice Memos", @"语音备忘录,录音,voice memos,voicememos,录音机,apple,苹果"],
        @[@"com.apple.facetime", @"FaceTime", @"视频通话,face time,facetime,通话,apple,苹果"],
        @[@"com.apple.MobileAddressBook", @"Contacts", @"通讯录,联系人,contacts,contact,电话簿,apple,苹果"],
        @[@"com.apple.mobileaddressbook", @"Contacts", @"通讯录,联系人,contacts,contact,电话簿,apple,苹果,group"], // group alias
        @[@"com.apple.DocumentsApp", @"Files", @"文件,files,files app,文件管理,文档,apple,苹果"],
        @[@"com.apple.findmy", @"Find My", @"查找,find my,findmy,定位,设备查找,apple,苹果"],
        @[@"com.apple.Home", @"Home", @"家庭,home,homekit,智能家居,apple,苹果"],
        @[@"com.apple.shortcuts", @"Shortcuts", @"快捷指令,shortcuts,自动化,workflow,快捷方式,apple,苹果"],
        @[@"com.apple.Translate", @"Translate", @"翻译,translate,翻译app,apple,苹果"],
        @[@"com.apple.Fitness", @"Fitness", @"健身,fitness,运动,锻炼,apple,苹果"],
        @[@"com.apple.Bridge", @"Watch", @"watch,apple watch,手表,watch app,apple,苹果"],
        @[@"com.apple.freeform", @"Freeform", @"无边记,freeform,画板,白板,apple,苹果"],
        @[@"com.apple.journal", @"Journal", @"日志,journal,日记,手记,apple,苹果"],
        @[@"com.apple.Passwords", @"Passwords", @"密码,passwords,password,密码管理,钥匙串,apple,苹果"],
        @[@"com.apple.measure", @"Measure", @"测距仪,measure,测量,尺子,apple,苹果"],
        @[@"com.apple.Magnifier", @"Magnifier", @"放大器,magnifier,放大镜,辅助功能,apple,苹果"],
        @[@"com.apple.tips", @"Tips", @"提示,tips,tip,使用技巧,apple,苹果"],
        @[@"com.apple.siri", @"Siri", @"siri,语音助手,智能助手,apple,苹果"],
        @[@"com.apple.games", @"Games", @"游戏,games,game,apple games,apple,苹果"],
        @[@"com.apple.gamecenter", @"Game Center", @"游戏中心,game center,gamecenter,游戏,apple,苹果"],
        @[@"com.apple.Image-Playground", @"Image Playground", @"图像游乐场,image playground,图像生成,ai,apple,苹果"],
        @[@"com.apple.Keynote", @"Keynote", @"讲演,keynote,幻灯片,演示文稿,apple,苹果,办公"],
        @[@"com.apple.Pages", @"Pages", @"文稿,pages,文档,文字处理,apple,苹果,办公"],
        @[@"com.apple.Numbers", @"Numbers", @"表格,numbers,电子表格,apple,苹果,办公"],
        @[@"com.apple.mobileme.fmip1", @"Find iPhone", @"查找 iPhone,find iphone,find my iphone,查找设备,apple,苹果"],
        @[@"com.apple.store.Jolly", @"Apple Store", @"apple store,苹果商店,零售店,apple,苹果,购物"],
        @[@"com.apple.supportapp", @"Apple Support", @"苹果支持,apple support,支持,售后,apple,苹果"],
        @[@"com.apple.Diagnostics", @"Diagnostics", @"诊断,diagnostics,诊断工具,检测,apple,苹果"],
        @[@"com.apple.DiagnosticsService", @"Diagnostics", @"诊断,diagnostics,诊断服务,检测,apple,苹果"],
        @[@"com.apple.PosterBoard", @"Wallpaper", @"墙纸,壁纸,wallpaper,桌面,poster,apple,苹果"],
        @[@"com.apple.MercuryPoster", @"Wallpaper", @"墙纸,壁纸,wallpaper,mercury,poster,apple,苹果"],
        @[@"com.apple.WallpaperKit.CollectionsPoster", @"Wallpaper Collections", @"墙纸,壁纸,wallpaper,壁纸合集,apple,苹果"],
        @[@"com.apple.PhotosUIPrivate.PhotosPosterProvider", @"Photo Wallpaper", @"照片墙纸,壁纸,photo wallpaper,wallpaper,apple,苹果"],
        @[@"com.apple.chrono.WidgetRenderer-Default", @"Widgets", @"小组件,组件,widgets,widget,桌面组件,apple,苹果"],
        @[@"com.apple.chrono.WidgetRenderer-Snapshots", @"Widget Snapshots", @"小组件,组件,widgets,widget snapshots,apple,苹果"],
        @[@"com.apple.chrono", @"Widgets", @"小组件,组件,widgets,widget,chrono,apple,苹果"],
        @[@"com.apple.ScreenshotServicesService", @"Screenshots", @"截图,screenshots,screenshot,截屏,apple,苹果"],
        @[@"com.apple.Sharing.AirDrop", @"AirDrop", @"隔空投送,airdrop,分享,传输,apple,苹果"],
        @[@"com.apple.AirDrop", @"AirDrop", @"隔空投送,airdrop,分享,传输,apple,苹果"], // group-friendly alias
        @[@"com.apple.Sharing", @"Sharing", @"共享,sharing,分享,隔空投送,airdrop,apple,苹果"],
        @[@"com.apple.AppleMediaServicesUI", @"Apple Media Services", @"apple media services,媒体服务,订阅,apple,苹果"],
        @[@"com.apple.AppleMediaServices", @"Apple Media Services", @"apple media services,媒体服务,订阅,apple,苹果"],
        @[@"com.apple.ClarityCamera", @"Assistive Access Camera", @"辅助访问相机,assistive access camera,clarity,辅助功能,apple,苹果"],
        @[@"com.apple.ClarityPhotos", @"Assistive Access Photos", @"辅助访问照片,assistive access photos,clarity,辅助功能,apple,苹果"],
        @[@"com.apple.SystemVoiceAssistant", @"Voice Assistant", @"语音助手,voice assistant,voiceover,朗读,辅助功能,apple,苹果"],
        @[@"com.apple.ShazamEventsApp", @"Shazam", @"shazam,识曲,音乐识别,apple,苹果"],
        @[@"com.apple.ScreenTimeWidgetApplication", @"Screen Time", @"屏幕使用时间,screen time,screentime,屏幕时间,家长控制,apple,苹果"],
        @[@"com.apple.ScreenTimeAgent", @"Screen Time", @"屏幕使用时间,screen time,screentime,屏幕时间,家长控制,apple,苹果"],
        @[@"com.apple.ScreenTime", @"Screen Time", @"屏幕使用时间,screen time,screentime,屏幕时间,家长控制,apple,苹果,group"], // group alias
        @[@"com.apple.DeviceActivity", @"Screen Time", @"屏幕使用时间,screen time,device activity,屏幕时间,家长控制,apple,苹果,group"], // group alias
        @[@"com.apple.CBRemoteSetup", @"Remote Setup", @"远程设置,remote setup,apple,苹果"],
        @[@"com.apple.DemoApp", @"Demo", @"演示,demo,apple,苹果"],
        @[@"com.apple.AAUIViewService", @"Apple Account", @"apple account,苹果账户,apple id,账号,账户,apple,苹果"],
        @[@"com.apple.AccountAuthenticationDialog", @"Account Sign-In", @"账号登录,account sign-in,登录,apple,苹果"],
        @[@"com.apple.StoreKitUISceneService", @"App Store Sheets", @"app store,商店,storekit,apple,苹果"],
        @[@"com.apple.NewDeviceOutreachApp", @"New Device Setup", @"新设备,new device setup,设置,apple,苹果"],
        @[@"com.apple.PDUIApp", @"Printing", @"打印,printing,print,apple,苹果"],
        @[@"com.apple.EventViewService", @"Events", @"事件,events,日历,event,apple,苹果"],
        @[@"com.apple.MXUIService", @"Media Picker", @"媒体选择,media picker,照片选择,apple,苹果"],
        @[@"com.apple.ctkui", @"Smart Card", @"智能卡,smart card,ctk,apple,苹果"],
        @[@"com.apple.InCallService", @"Call Screen", @"通话界面,call screen,来电,apple,苹果"],
        @[@"com.apple.springboard", @"SpringBoard", @"主屏幕,springboard,桌面,home screen,系统界面,apple,苹果"],
        @[@"com.apple.SpringBoard", @"SpringBoard", @"主屏幕,springboard,桌面,home screen,系统界面,apple,苹果"],
        @[@"com.apple.SafariViewService", @"Safari View", @"safari view,safari,浏览器,apple,苹果"],
        @[@"com.apple.mobilesms.compose", @"Message Compose", @"信息,短信,message compose,写信息,apple,苹果"],
        @[@"com.apple.CompanionViewService", @"Companion", @"companion,配对,手表,watch,apple,苹果"],
        @[@"com.apple.musicrecognition", @"Music Recognition", @"音乐识别,music recognition,shazam,识曲,apple,苹果"],
        @[@"com.apple.FontInstallViewService", @"Font Install", @"字体,font install,字体安装,apple,苹果"],
        @[@"com.apple.CMViewSrvc", @"Continuity Markup", @"连续互通,continuity markup,标记,apple,苹果"],
        @[@"com.apple.AppleCashStickerPackHost", @"Apple Cash Stickers", @"apple cash,贴纸,stickers,apple,苹果"],
        @[@"com.apple.TVSetupUIService", @"Apple TV Setup", @"apple tv,tv setup,电视设置,apple,苹果"],
        @[@"com.apple.HearingApp", @"Hearing", @"听力,hearing,助听,辅助功能,apple,苹果"],
        @[@"com.apple.CompanionSetup", @"Companion Setup", @"配对设置,companion setup,手表,watch,apple,苹果"],
        @[@"com.apple.CarPlayWallpaper", @"CarPlay Wallpaper", @"carplay,墙纸,壁纸,carplay wallpaper,apple,苹果"],
        @[@"com.apple.CloudKit.ShareBear", @"iCloud Sharing", @"icloud,共享,sharing,sharebear,cloudkit,apple,苹果"],
        @[@"com.apple.EnhancedLogging", @"Enhanced Logging", @"增强日志,enhanced logging,日志,logging,apple,苹果"],
        @[@"com.apple.tcc.AuthorizationPromptService", @"Privacy Prompts", @"隐私,privacy,权限,tcc,授权,apple,苹果"],
        @[@"com.apple.WebContentFilter.remoteUI.WebContentAnalysisUI", @"Content Filter", @"内容过滤,content filter,web filter,家长控制,apple,苹果"],
        @[@"com.apple.SystemPaperViewService", @"Quick Note", @"快速备忘录,quick note,速记,备忘录,apple,苹果"],
        @[@"com.apple.HeadphoneProxService", @"Headphones", @"耳机,headphones,airpods,apple,苹果"],
        @[@"com.apple.datadetectors.DDActionsService", @"Data Detectors", @"数据检测,data detectors,链接,apple,苹果"],
        @[@"com.apple.ServicesPaymentAngel", @"Apple Pay", @"apple pay,支付,付款,apple,苹果"],
        @[@"com.apple.HomeCaptiveViewService", @"Wi-Fi Login", @"wifi,wi-fi,登录,无线局域网,captive,apple,苹果"],
        @[@"com.apple.CarTirePressure", @"Tire Pressure", @"胎压,tire pressure,carplay,apple,苹果"],
        @[@"com.apple.FCAuthenticationUI", @"Authentication", @"认证,authentication,face id,touch id,apple,苹果"],
        @[@"com.apple.icloud.FindMyDevice.FindMyExtensionContainer", @"Find My", @"查找,find my,findmy,icloud,apple,苹果"],
        @[@"com.apple.messages.RemoteAlerts", @"Messages Alerts", @"信息,消息,remote alerts,提醒,apple,苹果"],
        @[@"com.apple.AccessoryNotifications.SourceSelection", @"Accessory Source", @"配件,accessory,通知,apple,苹果"],
        @[@"com.apple.printcenter", @"Print Center", @"打印中心,print center,打印,apple,苹果"],
        @[@"com.apple.BarcodeScanner", @"Code Scanner", @"扫码,code scanner,条码,二维码,apple,苹果"],
        @[@"com.apple.AMSEngagementViewService", @"Apple Media Services", @"apple media services,媒体服务,订阅,apple,苹果"],
        @[@"com.apple.appManagedFeatures.Restrictions", @"Restrictions", @"限制,restrictions,家长控制,屏幕使用时间,apple,苹果"],
        @[@"com.apple.CarRadio", @"Car Radio", @"车载收音机,car radio,carplay,apple,苹果"],
        @[@"com.apple.PassbookUIService", @"Wallet Sheets", @"钱包,wallet,passbook,apple pay,apple,苹果"],
        @[@"com.apple.Spotlight", @"Spotlight", @"聚焦,spotlight,搜索,搜索栏,apple,苹果"],
        @[@"com.apple.InputUI", @"Keyboard", @"键盘,keyboard,输入法,input,apple,苹果"],
        @[@"com.apple.Wallpaper", @"Wallpaper", @"墙纸,壁纸,wallpaper,apple,苹果"],
        @[@"com.apple.icloud", @"iCloud", @"icloud,云,云盘,备份,同步,苹果云,apple,苹果"],
        @[@"com.apple.clouddocs", @"iCloud Drive", @"icloud,云盘,云文档,icloud drive,clouddocs,同步,文件,apple,苹果"],

        // ---- Apple daemons / system services seen in container lists ------
        @[@"com.apple.geod", @"Location Services", @"定位,定位服务,位置,gps,location,geod,地图,地理,地理位置,apple,苹果"],
        @[@"com.apple.locationd", @"Location Daemon", @"定位,定位守护进程,位置,location,locationd,gps,核心定位,apple,苹果"],
        @[@"com.apple.backboardd", @"BackBoard", @"触控,屏幕,事件,backboard,backboardd,touch,显示,输入,springboard,系统,apple,苹果"],
        @[@"com.apple.securityd", @"Security Daemon", @"安全,钥匙串,keychain,security,securityd,证书,加密,凭据,apple,苹果"],
        @[@"com.apple.containermanagerd", @"Container Manager", @"容器,容器管理器,containermanager,containermanagerd,mcm,沙盒,sandbox,数据容器,apple,苹果"],
        @[@"com.apple.mobilegestaltcache", @"MobileGestalt Cache", @"设备身份缓存,设备身份,机型,区域,越狱,mobilegestalt,mg,gestalt,cache,缓存,设备信息,设备标识,apple,苹果"],
        @[@"com.apple.MobileGestalt", @"MobileGestalt", @"设备身份,机型,区域,mobilegestalt,mg,gestalt,设备信息,apple,苹果"],
        @[@"com.apple.configurationprofiles", @"Configuration Profiles", @"配置描述文件,描述文件,监督,监督模式,配置,configuration,profiles,configurationprofiles,mdm,设备管理,apple,苹果"],
        @[@"com.apple.osanalytics", @"Analytics", @"分析数据,分析,崩溃日志,崩溃,日志,诊断,osanalytics,analytics,crash,logs,apple,苹果"],
        @[@"com.apple.installd", @"Installation Daemon", @"安装,安装守护进程,installd,install,ipa,应用安装,软件安装,app,apple,苹果"],
        @[@"com.apple.lsd", @"LaunchServices Daemon", @"应用列表,应用注册,launchservices,lsd,图标,应用信息,ls,apple,苹果"],
        @[@"com.apple.apsd", @"Apple Push Service", @"推送,推送服务,apsd,push,apns,通知,apple push,apple,苹果"],
        @[@"com.apple.identityservicesd", @"Identity Services", @"身份服务,identity,imessage,facetime,账号,推送,ids,apple,苹果"],
        @[@"com.apple.imagent", @"Messages Agent", @"信息,imessage,imagent,消息,聊天,推送,apple,苹果"],
        @[@"com.apple.mediaserverd", @"Media Server", @"媒体服务,媒体,mediaserver,media,音视频,audio,video,apple,苹果"],
        @[@"com.apple.assistantd", @"Siri Daemon", @"siri,语音助手,assistant,assistantd,智能助手,apple,苹果"],
        @[@"com.apple.nsurlsessiond", @"Background Downloads", @"后台下载,下载,nsurlsession,background,download,网络,apple,苹果"],
        @[@"com.apple.cloudd", @"iCloud Daemon", @"icloud,云服务,cloudd,同步,备份,云,apple,苹果"],
        @[@"com.apple.bird", @"iCloud Drive", @"icloud,云盘,云文档,icloud drive,bird,同步,文件,apple,苹果"],
        @[@"com.apple.analyticsd", @"Analytics Daemon", @"分析,分析数据,analytics,analyticsd,统计,诊断,日志,apple,苹果"],
        @[@"com.apple.diagnosticd", @"Diagnostics Daemon", @"诊断,diagnostic,diagnosticd,诊断日志,检测,日志,apple,苹果"],
        @[@"com.apple.bluetoothd", @"Bluetooth", @"蓝牙,bluetooth,bluetoothd,bt,无线,apple,苹果"],
        @[@"com.apple.bluetooth", @"Bluetooth", @"蓝牙,bluetooth,bt,无线,apple,苹果,group"], // group alias
        @[@"com.apple.wifid", @"Wi-Fi", @"无线局域网,wifi,wi-fi,wifid,无线,网络,apple,苹果"],
        @[@"com.apple.wifi", @"Wi-Fi", @"无线局域网,wifi,wi-fi,无线,网络,apple,苹果,group"], // group alias
        @[@"com.apple.CommCenter", @"Cellular", @"蜂窝网络,蜂窝,cellular,commcenter,基带,运营商,信号,sim,apple,苹果"],
        @[@"com.apple.commcenter", @"Cellular", @"蜂窝网络,蜂窝,cellular,commcenter,基带,运营商,信号,sim,apple,苹果"],
        @[@"com.apple.tccd", @"Privacy & Security", @"隐私,权限,privacy,tcc,tccd,安全,授权,跟踪,apple,苹果"],
        @[@"com.apple.profiled", @"Profiles Daemon", @"描述文件,配置描述文件,profiles,profiled,mdm,监督,配置,apple,苹果"],
        @[@"com.apple.configd", @"Configuration Daemon", @"配置,config,configd,配置守护进程,网络配置,apple,苹果"],
        @[@"com.apple.homed", @"HomeKit Daemon", @"家庭,homekit,homed,智能家居,配件,apple,苹果"],
        @[@"com.apple.healthd", @"Health Daemon", @"健康,health,healthd,健康数据,apple,苹果"],
        @[@"com.apple.passd", @"Wallet Daemon", @"钱包,wallet,pass,passd,卡包,apple pay,apple,苹果"],
        @[@"com.apple.appstored", @"App Store Daemon", @"应用商店,app store,appstored,商店,下载,更新,安装,apple,苹果"],
        @[@"com.apple.WebKit", @"WebKit", @"网页,webkit,浏览器,web,网页内核,apple,苹果"],
        @[@"com.apple.WebKit.Networking", @"WebKit Networking", @"网页,webkit,网络,networking,浏览器,apple,苹果"],
        @[@"com.apple.WebKit.WebContent", @"WebKit WebContent", @"网页,webkit,webcontent,浏览器,apple,苹果"],
        @[@"com.apple.WebKit.GPU", @"WebKit GPU", @"网页,webkit,gpu,浏览器,渲染,apple,苹果"],
        @[@"com.apple.runningboardd", @"RunningBoard", @"进程管理,进程,runningboard,runningboardd,后台,系统,守护进程,apple,苹果"],
        @[@"com.apple.sharingd", @"Sharing Daemon", @"共享,隔空投送,airdrop,sharing,sharingd,接力,handoff,apple,苹果"],
        @[@"com.apple.akd", @"AuthKit Daemon", @"账号,apple id,akd,认证,登录,账户,apple,苹果"],
        @[@"com.apple.mobileassetd", @"Mobile Asset Daemon", @"资源,素材,mobileasset,mobileassetd,字体,更新,apple,苹果"],

        // ---- Bare daemon identifiers (some container xattrs omit the prefix) -
        @[@"geod", @"Location Services", @"定位,定位服务,位置,gps,location,geod,地图,地理,apple,苹果"],
        @[@"backboardd", @"BackBoard", @"触控,屏幕,事件,backboard,backboardd,touch,显示,输入,springboard,系统,apple,苹果"],
        @[@"securityd", @"Security Daemon", @"安全,钥匙串,keychain,security,securityd,证书,加密,凭据,apple,苹果"],
        @[@"containermanagerd", @"Container Manager", @"容器,容器管理器,containermanager,containermanagerd,mcm,沙盒,sandbox,数据容器,apple,苹果"],
        @[@"springboard", @"SpringBoard", @"主屏幕,springboard,springboard,桌面,home screen,系统界面,apple,苹果"],
        @[@"SpringBoard", @"SpringBoard", @"主屏幕,springboard,springboard,桌面,home screen,系统界面,apple,苹果"],
        @[@"mobilegestaltcache", @"MobileGestalt Cache", @"设备身份缓存,设备身份,机型,区域,越狱,mobilegestalt,mg,gestalt,cache,缓存,设备信息,设备标识,apple,苹果"],

        // ---- System groups (the suffix entries above/below handle group.*) -
        @[@"systemgroup.com.apple.mobilegestaltcache", @"MobileGestalt Cache", @"设备身份缓存,设备身份,机型,区域,越狱,mobilegestalt,mg,gestalt,cache,缓存,设备信息,设备标识,系统组,systemgroup,系统,apple,苹果"],
        @[@"systemgroup.com.apple.configurationprofiles", @"Configuration Profiles", @"配置描述文件,描述文件,监督,监督模式,配置,configuration,profiles,configurationprofiles,mdm,设备管理,系统组,systemgroup,系统,apple,苹果"],
        @[@"systemgroup.com.apple.osanalytics", @"Analytics", @"分析数据,分析,崩溃日志,崩溃,日志,诊断,osanalytics,analytics,crash,logs,系统组,systemgroup,系统,apple,苹果"],

        // ---- Common third-party apps (App Store bundle IDs) ----------------
        @[@"com.tencent.xin", @"WeChat", @"微信,wechat,weixin,聊天,社交,tencent,腾讯,支付,朋友圈,小程序,视频号"],
        @[@"com.tencent.mqq", @"QQ", @"QQ,qq,腾讯,tencent,聊天,社交,即时通讯,消息"],
        @[@"com.tencent.ww", @"WeCom", @"企业微信,wecom,企微,腾讯,tencent,办公,聊天,企业"],
        @[@"com.tencent.qqmail", @"QQ Mail", @"QQ邮箱,qqmail,邮箱,邮件,tencent,腾讯,mail"],
        @[@"com.tencent.live4iphone", @"Tencent Video", @"腾讯视频,腾讯,tencent,视频,影视,综艺,电视剧,tencent video"],
        @[@"com.alipay.iphoneclient", @"Alipay", @"支付宝,alipay,支付,付款,蚂蚁,钱包,扫码,余额宝"],
        @[@"com.taobao.taobao4iphone", @"Taobao", @"淘宝,taobao,购物,阿里,阿里巴巴,天猫,电商,买"],
        @[@"com.sina.weibo", @"Weibo", @"微博,weibo,新浪,sina,社交,热搜"],
        @[@"com.ss.iphone.ugc.Aweme", @"Douyin", @"抖音,douyin,短视频,字节跳动,bytedance,tiktok,视频,直播"],
        @[@"tv.danmaku.bilianime", @"Bilibili", @"哔哩哔哩,哔哩,B站,bilibili,弹幕,视频,番剧,直播"],
        @[@"com.xingin.xhs", @"Xiaohongshu", @"小红书,xiaohongshu,xhs,rednote,红书,种草,社交,笔记,购物"],
        @[@"com.laiwang.DingTalk", @"DingTalk", @"钉钉,dingtalk,阿里,alibaba,办公,企业,打卡,会议"],
        @[@"com.baidu.BaiduMobile", @"Baidu", @"百度,baidu,搜索,浏览器,资讯,网盘"],
        @[@"com.baidu.BaiduMap", @"Baidu Maps", @"百度地图,地图,导航,baidu,百度,出行"],
        @[@"com.netease.cloudmusic", @"NetEase Cloud Music", @"网易云音乐,网易云,云音乐,netease,cloudmusic,音乐,听歌,歌单"],
        @[@"com.qiyi.iphone", @"iQIYI", @"爱奇艺,iqiyi,奇艺,视频,影视,综艺,电视剧"],
        @[@"com.zhihu.ios", @"Zhihu", @"知乎,zhihu,问答,知识,社区,专栏"],
        @[@"com.meituan.imeituan", @"Meituan", @"美团,meituan,外卖,团购,生活服务,点评,酒店"],
        @[@"com.360buy.jdmobile", @"JD", @"京东,jd,购物,电商,快递,商城"],
        @[@"com.xunmeng.pinduoduo", @"Pinduoduo", @"拼多多,pinduoduo,pdd,购物,电商,百亿补贴,团购"],
        @[@"ph.telegra.Telegraph", @"Telegram", @"电报,telegram,tg,纸飞机,聊天,社交,加密,即时通讯"],
        @[@"net.whatsapp.WhatsApp", @"WhatsApp", @"whatsapp,wa,聊天,社交,meta,即时通讯,语音"],
        @[@"org.whispersystems.signal", @"Signal", @"signal,加密,聊天,隐私,即时通讯,安全"],
        @[@"com.facebook.Facebook", @"Facebook", @"脸书,facebook,fb,社交,meta,动态"],
        @[@"com.facebook.Messenger", @"Messenger", @"messenger,聊天,社交,facebook,meta,即时通讯"],
        @[@"com.burbn.instagram", @"Instagram", @"ins,instagram,ig,照片,社交,meta,短视频"],
        @[@"com.atebits.Tweetie2", @"X", @"X,Twitter,推特,twitter,社交,推文"],
        @[@"com.zhiliaoapp.musically", @"TikTok", @"TikTok,抖音国际版,tiktok,短视频,字节跳动,bytedance,视频"],
        @[@"com.google.ios.youtube", @"YouTube", @"油管,youtube,视频,google,谷歌,直播"],
        @[@"com.google.chrome.ios", @"Chrome", @"谷歌浏览器,chrome,浏览器,google,谷歌,browser"],
        @[@"com.google.Gmail", @"Gmail", @"谷歌邮箱,gmail,邮箱,邮件,mail,google,谷歌"],
        @[@"com.google.Drive", @"Google Drive", @"谷歌云盘,云盘,网盘,drive,google,谷歌,文件"],
        @[@"com.google.Maps", @"Google Maps", @"谷歌地图,地图,导航,maps,google,谷歌"],
        @[@"com.google.Docs", @"Google Docs", @"谷歌文档,文档,docs,google,谷歌,办公"],
        @[@"com.google.Sheets", @"Google Sheets", @"谷歌表格,表格,sheets,google,谷歌,办公"],
        @[@"com.google.photos", @"Google Photos", @"谷歌相册,照片,相册,photos,google,谷歌,图库"],
        @[@"com.google.GoogleMobile", @"Google", @"谷歌,google,搜索,浏览器,资讯"],
        @[@"com.microsoft.Office.Outlook", @"Outlook", @"微软邮箱,outlook,邮箱,邮件,mail,microsoft,微软"],
        @[@"com.microsoft.skype.teams", @"Microsoft Teams", @"微软团队,teams,微软,microsoft,团队,会议,办公,聊天"],
        @[@"com.microsoft.Office.Word", @"Word", @"微软,word,文档,文字处理,办公,doc,microsoft"],
        @[@"com.microsoft.Office.Excel", @"Excel", @"表格,excel,微软,办公,电子表格,microsoft,xls"],
        @[@"com.microsoft.Office.PowerPoint", @"PowerPoint", @"PPT,演示,powerpoint,微软,办公,幻灯片,microsoft"],
        @[@"com.microsoft.Office.OneNote", @"OneNote", @"笔记,onenote,微软,办公,笔记本,microsoft"],
        @[@"com.microsoft.skydrive", @"OneDrive", @"微软云盘,onedrive,云盘,网盘,微软,microsoft,云存储"],
        @[@"com.microsoft.msedge", @"Microsoft Edge", @"edge,浏览器,微软,microsoft,browser,网页"],
        @[@"com.getdropbox.Dropbox", @"Dropbox", @"dropbox,网盘,云盘,存储,文件,同步"],
        @[@"notion.id", @"Notion", @"notion,笔记,知识库,文档,协作,工作区"],
        @[@"com.spotify.client", @"Spotify", @"音乐,听歌,spotify,music,播客,歌单"],
        @[@"com.netflix.Netflix", @"Netflix", @"奈飞,netflix,视频,影视,剧集,电影"],
        @[@"com.hammerandchisel.discord", @"Discord", @"聊天,语音,社区,游戏,discord,服务器"],
        @[@"com.tinyspeck.chatlyio", @"Slack", @"slack,团队,办公,聊天,频道,协作"],
        @[@"us.zoom.videomeetings", @"Zoom", @"zoom,会议,视频会议,会议软件,在线会议"],
        @[@"com.amazon.Amazon", @"Amazon", @"亚马逊,amazon,购物,电商,kindle"],
        @[@"com.reddit.Reddit", @"Reddit", @"reddit,论坛,社区,帖子,社交"],
        @[@"com.linkedin.LinkedIn", @"LinkedIn", @"领英,linkedin,职场,招聘,社交,职业"],
        @[@"com.github.stormbreaker.prod", @"GitHub", @"github,代码,仓库,git,编程,开发,issues,prs,开发工具"],
        @[@"com.openai.chat", @"ChatGPT", @"聊天,ai,人工智能,openai,chatgpt,gpt,助手,问答"],
        @[@"com.anthropic.claude", @"Claude", @"聊天,ai,人工智能,anthropic,claude,助手,问答"],
        @[@"com.deepseek.chat", @"DeepSeek", @"深度求索,聊天,ai,人工智能,deepseek,助手,问答,大模型"],
        @[@"com.mojang.minecraftpe", @"Minecraft", @"我的世界,游戏,minecraft,沙盒,方块,mojang,建造"],

        // ---- Shell / terminal and this app --------------------------------
        @[@"app.ish.iSH", @"iSH", @"iSH,shell,终端,命令行,linux,模拟器,alpine,terminal"],
        @[@"AsheKube.app.a-Shell", @"a-Shell", @"a-shell,ashell,shell,终端,命令行,terminal,命令行工具,脚本,本地,python"],
        @[@"AsheKube.a-Shell", @"a-Shell", @"a-shell,ashell,shell,终端,命令行,terminal,脚本,group"], // group alias: group.AsheKube.a-Shell
        @[@"com.iosaresearch.wqfilebrowser", @"WQ File Browser", @"WQ 文件浏览器,wqfilebrowser,文件浏览器,文件,浏览器,沙盒,worse_query,越狱,研究,group"],
    ];

    NSMutableDictionary<NSString *, NSString *> *names =
        [NSMutableDictionary dictionaryWithCapacity:rows.count];
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *keywords =
        [NSMutableDictionary dictionaryWithCapacity:rows.count];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    for (NSArray<NSString *> *row in rows) {
        if (row.count < 3) continue;
        NSString *identifier = [row[0] stringByTrimmingCharactersInSet:whitespace];
        NSString *name = [row[1] stringByTrimmingCharactersInSet:whitespace];
        NSString *keywordText = row[2];
        if (identifier.length == 0 || name.length == 0) continue;

        NSMutableArray<NSString *> *list = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];

        // Always expose the display name and the bundle-id fragments.
        NSMutableArray<NSString *> *automatic = [NSMutableArray arrayWithObjects:name, identifier, nil];
        NSRange finalDot = [identifier rangeOfString:@"." options:NSBackwardsSearch];
        if (finalDot.location != NSNotFound && finalDot.location + 1 < identifier.length) {
            NSString *lastComponent = [identifier substringFromIndex:finalDot.location + 1];
            if (![lastComponent isEqualToString:identifier]) {
                [automatic addObject:lastComponent];
            }
        }
        for (NSString *raw in automatic) {
            NSString *keyword = [raw stringByTrimmingCharactersInSet:whitespace];
            if (keyword.length > 0 && ![seen containsObject:keyword]) {
                [seen addObject:keyword];
                [list addObject:keyword];
            }
        }

        for (NSString *raw in [keywordText componentsSeparatedByString:@","]) {
            NSString *keyword = [raw stringByTrimmingCharactersInSet:whitespace];
            if (keyword.length > 0 && ![seen containsObject:keyword]) {
                [seen addObject:keyword];
                [list addObject:keyword];
            }
        }

        names[identifier] = name;
        keywords[identifier] = [list copy];
    }

    gKnownNames = [names copy];
    gKnownKeywords = [keywords copy];
    NSLog(@"[WQFileBrowser] built-in known names: %lu", (unsigned long)gKnownNames.count);
}

static void WQEnsureKnownNamesLoaded(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        WQBuildKnownNames();
    });
}

static NSString *WQTrimmedKnownString(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

NSString *WQStripGroupIdentifierPrefix(NSString *identifier) {
    if (identifier.length == 0) return nil;
    for (NSString *prefix in @[@"systemgroup.", @"group."]) {
        if ([identifier hasPrefix:prefix] && identifier.length > prefix.length) {
            NSString *suffix = [identifier substringFromIndex:prefix.length];
            return suffix.length > 0 ? suffix : nil;
        }
    }
    return nil;
}

static NSString *WQLookupKnownExactName(NSString *identifier) {
    return identifier.length > 0 ? gKnownNames[identifier] : nil;
}

// Longest known dot-delimited parent of `identifier`. Bare top-level
// components ("com", "apple", ...) are never matched: a candidate parent must
// still contain a dot (at least two components).
static NSString *WQLookupKnownParentName(NSString *identifier) {
    NSString *candidate = identifier;
    while (candidate.length > 0) {
        NSRange dot = [candidate rangeOfString:@"." options:NSBackwardsSearch];
        if (dot.location == NSNotFound || dot.location == 0) break;
        candidate = [candidate substringToIndex:dot.location];
        if ([candidate rangeOfString:@"."].location == NSNotFound) break;
        NSString *name = gKnownNames[candidate];
        if (name.length > 0) return name;
    }
    return nil;
}

// Exact match first, then the longest known parent. Used for group suffixes.
static NSString *WQLookupKnownNameOrParent(NSString *identifier) {
    NSString *name = WQLookupKnownExactName(identifier);
    if (name.length > 0) return name;
    return WQLookupKnownParentName(identifier);
}

NSString *WQKnownExactNameForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return nil;
    WQEnsureKnownNamesLoaded();
    NSString *key = WQTrimmedKnownString(identifier);
    if (key.length == 0) return nil;
    return WQLookupKnownExactName(key);
}

NSString *WQKnownNameForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return nil;
    WQEnsureKnownNamesLoaded();
    NSString *key = WQTrimmedKnownString(identifier);
    if (key.length == 0) return nil;

    // 1. Exact identifier (known exact ids always win).
    NSString *name = WQLookupKnownExactName(key);
    if (name.length > 0) return name;

    // 2. group./systemgroup. identifiers: resolve the stripped suffix, then
    //    its longest known parent (e.g. group.com.tencent.xin.Foo).
    NSString *suffix = WQStripGroupIdentifierPrefix(key);
    if (suffix != nil) {
        NSString *current = key;
        while ((suffix = WQStripGroupIdentifierPrefix(current)) != nil) {
            name = WQLookupKnownNameOrParent(suffix);
            if (name.length > 0) return name;
            current = suffix;
        }
        return nil;
    }

    // 3. Other identifiers: longest known parent, e.g. PluginKit / extension
    //    ids (com.tencent.xin.ShareExtension) and iLoader instance ids
    //    (com.iosaresearch.wqfilebrowser.534NAW8TFA). Bare components such as
    //    "com" or "apple" are never matched.
    return WQLookupKnownParentName(key);
}

static void WQAppendKnownKeywords(NSMutableArray<NSString *> *result,
                                  NSMutableSet<NSString *> *seen,
                                  NSString *identifier) {
    NSArray<NSString *> *list = gKnownKeywords[identifier];
    for (NSString *keyword in list) {
        if (keyword.length > 0 && ![seen containsObject:keyword]) {
            [seen addObject:keyword];
            [result addObject:keyword];
        }
    }
}

// Adds the known keywords of every dot-delimited parent of `identifier`,
// mirroring the parent fallback in WQKnownNameForIdentifier(). Bare top-level
// components ("com", "apple", ...) are skipped.
static void WQAppendKnownParentKeywords(NSMutableArray<NSString *> *result,
                                        NSMutableSet<NSString *> *seen,
                                        NSString *identifier) {
    NSString *candidate = identifier;
    while (candidate.length > 0) {
        NSRange dot = [candidate rangeOfString:@"." options:NSBackwardsSearch];
        if (dot.location == NSNotFound || dot.location == 0) break;
        candidate = [candidate substringToIndex:dot.location];
        if ([candidate rangeOfString:@"."].location == NSNotFound) break;
        WQAppendKnownKeywords(result, seen, candidate);
    }
}

NSArray<NSString *> *WQKnownKeywordsForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return @[];
    WQEnsureKnownNamesLoaded();
    NSString *key = WQTrimmedKnownString(identifier);
    if (key.length == 0) return @[];

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // Exact identifier first, then its known parents (so extension ids such as
    // com.tencent.xin.ShareExtension inherit WeChat's keywords).
    WQAppendKnownKeywords(result, seen, key);
    WQAppendKnownParentKeywords(result, seen, key);

    // For group./systemgroup. identifiers also include the stripped suffixes
    // and their known parents.
    NSString *current = key;
    NSString *suffix = nil;
    while ((suffix = WQStripGroupIdentifierPrefix(current)) != nil) {
        WQAppendKnownKeywords(result, seen, suffix);
        WQAppendKnownParentKeywords(result, seen, suffix);
        current = suffix;
    }
    return [result copy];
}

NSArray<NSString *> *WQKnownIdentifiers(void) {
    WQEnsureKnownNamesLoaded();
    return [gKnownNames.allKeys sortedArrayUsingSelector:@selector(compare:)];
}
