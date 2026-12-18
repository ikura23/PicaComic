part of 'settings_page.dart';

/// 设置页搜索索引（issue #75）。
///
/// 重要：这里的条目与设置页各分类实际渲染的设置项一一对应。新增、重命名或
/// 删除设置项时，请同步维护本索引，确保所有设置都能被搜索到。
///
/// `title` 沿用页面传给 `.tl` 的源字符串，因此会自动跟随语言切换。`category`
/// 直接对应新设置页的 9 个一级分类（0..8），点击搜索结果即可跳到对应分类。
int _picaCategory(int veneraCategory) => switch (veneraCategory) {
      0 => 0, // 外观与交互
      1 => 1, // 浏览与过滤
      2 => 2, // 阅读设置
      3 => 3, // 收藏与历史
      4 => 4, // 漫画源
      5 => 5, // AI 翻译
      6 => 6, // 存储、下载与同步
      7 => 7, // 网络与安全
      8 => 8, // 关于与诊断
      _ => veneraCategory,
    };

class _SettingsSearchEntry {
  const _SettingsSearchEntry(
    this.title,
    this.category, {
    this.keywords = const [],
    this.visible,
  });

  /// 与页面传给 `.tl` 的源字符串保持一致的设置标题。
  final String title;

  /// 新设置页一级分类下标（0..8）。
  final int category;

  /// 标题之外的额外匹配词，包含英文关键词与自然的大白话中文同义词。
  final List<String> keywords;

  /// 可选的可用性判断，镜像页面自身的条件显示逻辑，避免搜索结果指向当前
  /// 平台并不存在的设置项。
  final bool Function()? visible;

  String get targetTitle => title == '自定义翻译脚本' ? 'LLM 服务商' : title;

  String? get fallbackTitle => switch (title) {
        '锐化强度' || '清晰度' || '对比度' || '色彩鲜艳度' => '图像增强',
        '章节末尾显示评论' || '下载时保存章节评论' => '显示章节评论',
        '设置缓存限制' => '缓存限制',
        '自动同步数据' || '跳过同步字段' => '数据同步',
        '深度体检' || '回退上一版本' => '源状态',
        '重新选优' => 'JM 线路',
        '打开日志' => '应用日志',
        '自定义翻译脚本' => 'LLM 服务商',
        '选择模型' => 'LLM 模型',
        _ => null,
      };

  String? get section {
    if (category == 0) {
      return switch (title) {
        '主题选择' ||
        '字体' ||
        '导入字体' ||
        '字体管理器' ||
        '深色模式' ||
        '纯黑色模式' ||
        'Fluent UI' ||
        '液态玻璃效果和导航栏' =>
          '主题与外观',
        '语言' || '刷新率策略' => '语言与刷新率',
        _ => '外观与交互',
      };
    }
    if (category == 1) {
      return switch (title) {
        '初始页面' ||
        '默认搜索源' ||
        '页面入口自定义' ||
        '探索页面' ||
        '分类页面' ||
        '网络收藏页面' =>
          '浏览入口',
        '检查剪切板中的链接' || '自动识别剪贴板 JM 号' => '剪贴板识别',
        '关键词屏蔽' || '完全隐藏屏蔽的作品' => '内容过滤',
        _ => '列表与封面微调',
      };
    }
    if (category == 2) {
      return switch (title) {
        '阅读模式' ||
        '画面对齐方式' ||
        '点按翻页' ||
        '点按翻页动效' ||
        '左右点击均向下一页' ||
        '反转点按翻页' ||
        '使用音量键翻页' ||
        '自动翻页时间间隔' ||
        '宽屏时显示控制按钮' ||
        '图片预加载' ||
        '双击缩放' ||
        '显示页面信息' =>
          '阅读与翻页',
        '保持屏幕常亮' ||
        '深色模式下降低图片亮度' ||
        '固定屏幕方向' ||
        '始终显示状态栏' ||
        '在阅读器中显示时间和电量信息' ||
        '使用深色背景' ||
        '动图播放倍速' ||
        '动图循环方式（重新加载生效）' =>
          '画面与动图',
        '显示章节评论' ||
        '章节末尾显示评论' ||
        '下载时保存章节评论' ||
        '管理已保存的章节评论' ||
        '下载漫画时保存普通评论' ||
        '管理已保存的普通评论' =>
          '阅读评论',
        '图像增强' || '锐化强度' || '清晰度' || '对比度' || '色彩鲜艳度' => '图像增强',
        _ => '阅读设置',
      };
    }
    if (category == 3) {
      return switch (title) {
        '快速收藏' ||
        '新收藏添加至' ||
        '阅读后移动本地收藏至' ||
        '下拉更新拉取页数' =>
          '收藏排序与位置',
        '点击漫画时' || '排序方式' || '按最新收藏更新页数' || '筛选与排序' => '点击与更新行为',
        _ => '收藏与历史',
      };
    }
    if (category == 4) {
      return switch (title) {
        '漫画源' || '添加漫画源' || '仓库地址' || '常用漫画源(github)' => '漫画源管理',
        '源状态' || '自动更新源与分流' || '深度体检' || '回退上一版本' => '源状态与维护',
        _ => '漫画源',
      };
    }
    if (category == 5) {
      return switch (title) {
        'AI 翻译' ||
        'AI 翻译怎么用' ||
        '阅读时翻译页面' ||
        'LLM 服务商' ||
        '翻译提示词' ||
        '测试翻译' ||
        '自定义翻译脚本' ||
        'LLM 模型' ||
        '选择模型' =>
          '翻译服务',
        '源语言' ||
        '目标语言' ||
        '自定义语言' ||
        '翻译模型' ||
        '模型下载源' ||
        '模型占用空间' ||
        '提示词格式' ||
        '文字检测模型' =>
          '模型与语言',
        '性能模式' ||
        '高级设置' ||
        '文字消除' ||
        '预翻译每次请求合并页数' ||
        'OCR 并行数（0 = 自动）' ||
        '图片下载并发数' ||
        '翻译请求并发数' ||
        '清除翻译结果' =>
          '高级翻译设置',
        _ => '翻译偏好',
      };
    }
    if (category == 6) {
      return switch (title) {
        '本地漫画的存储路径' ||
        '设置下载目录' ||
        '下载线程数' ||
        'App数据目录' ||
        '转移数据' ||
        '允许储存权限' =>
          '存储与下载',
        '缓存大小' || '清除缓存' || '缓存限制' || '设置缓存限制' => '缓存管理',
        '导出用户数据' || '导入用户数据' || '选择本地备份' || '从文件补导历史搜索' => '数据导入导出',
        '数据同步' || '从 WebDAV 恢复' || '自动同步数据' || '跳过同步字段' => 'WebDAV 云同步',
        '文件管理器' || '删除所有数据' => '文件与清理',
        _ => '存储、下载与同步',
      };
    }
    if (category == 7) {
      return switch (title) {
        '网络诊断' || 'JM 线路' || '重新选优' => '网络诊断',
        '代理设置' => '代理设置',
        '需要身份验证' || '阻止屏幕截图' || '忽略电池优化' || '应用链接' => '应用安全与权限',
        'Hosts' || '高级 / 已废弃' || '规则' => '高级与已废弃',
        _ => '网络与安全',
      };
    }
    if (category == 8) {
      return switch (title) {
        '检查更新' || '启动时检查更新' || '历史版本' => '版本与更新',
        '使用方法' ||
        '开源许可证' ||
        '项目地址' ||
        '问题反馈 (Github)' ||
        '用户协议与免责声明' =>
          '帮助与关于',
        '应用日志' ||
        'Debug' ||
        '重新加载配置文件' ||
        '打开日志' ||
        '忽略证书错误' ||
        'JS Evaluator' =>
          '诊断与调试',
        _ => '关于与诊断',
      };
    }
    return null;
  }

  String get path {
    final group = section;
    const commonGroups = {
      '外观与交互',
      '浏览与过滤',
      '阅读设置',
      '收藏与历史',
      '漫画源',
      'AI 翻译',
      '存储、下载与同步',
      '网络与安全',
      '关于与诊断',
    };
    return [
      categories[_picaCategory(category)].tl,
      if (group != null && !commonGroups.contains(group)) group.tl,
      if (targetTitle != title) targetTitle.tl,
    ].join(' / ');
  }
}

/// 完整搜索索引。仅构建一次；`visible` 条件在匹配时惰性求值，因此可在 [App]
/// 初始化之前安全创建。
final _settingsSearchIndex = <_SettingsSearchEntry>[
  // --- 0：外观与交互 ---
  const _SettingsSearchEntry(
    '主题选择',
    0,
    keywords: [
      '主题模式',
      '主题色',
      '配色',
      '强调色',
      '颜色',
      '动态取色',
      '深色',
      '浅色',
      '暗色',
      'theme',
      'color',
      'accent',
      'dynamic',
    ],
  ),
  const _SettingsSearchEntry(
    '字体',
    0,
    keywords: ['字体', '字型', '字号', '默认字体', '系统字体', 'font', 'font family'],
  ),
  const _SettingsSearchEntry(
    '导入字体',
    0,
    keywords: ['添加字体', '安装字体', '字体文件', 'ttf', 'otf', '导入', 'font'],
  ),
  const _SettingsSearchEntry(
    '字体管理器',
    0,
    keywords: ['管理字体', '删除字体', '字体列表', '字体', 'font'],
  ),
  const _SettingsSearchEntry(
    '深色模式',
    0,
    keywords: [
      '暗黑',
      '暗色',
      '夜间',
      '夜间模式',
      '跟随系统',
      '深色',
      '黑色',
      '主题',
      'dark',
      'theme',
      'mode',
    ],
  ),
  const _SettingsSearchEntry(
    '纯黑色模式',
    0,
    keywords: [
      '纯黑',
      'amoled',
      'oled',
      '黑色背景',
      '省电',
      '暗黑',
      '深色',
      'pure black',
      'dark',
    ],
  ),
  const _SettingsSearchEntry(
    'Fluent UI',
    0,
    keywords: [
      '实验性',
      '界面',
      '微软',
      '桌面',
      '皮肤',
      '外观',
      'fluent',
      'ui',
      'windows',
    ],
  ),
  const _SettingsSearchEntry(
    '液态玻璃效果和导航栏',
    0,
    keywords: [
      '液态玻璃',
      '毛玻璃',
      '玻璃',
      '实验性',
      '导航栏',
      '模糊',
      '外观',
      'liquid glass',
      'glass',
    ],
  ),
  const _SettingsSearchEntry(
    '语言',
    0,
    keywords: [
      '多语言',
      '中文',
      '英文',
      '繁体',
      '简体',
      '系统语言',
      'locale',
      'language',
    ],
  ),
  _SettingsSearchEntry(
    '刷新率策略',
    0,
    keywords: [
      '刷新率',
      '高刷',
      '高刷新率',
      '120hz',
      '90hz',
      '60hz',
      '自动高刷',
      '锁60',
      '省电',
      '丝滑',
      '流畅',
      'refresh rate',
      'refresh',
      'hz',
      'display',
      'screen',
      'battery',
    ],
    visible: () => App.isAndroid,
  ),

  // --- 1：浏览与过滤 ---
  const _SettingsSearchEntry(
    '初始页面',
    1,
    keywords: ['启动页', '首页', '默认页面', '起始页', '打开应用', 'home', 'initial', 'start'],
  ),
  const _SettingsSearchEntry(
    '默认搜索源',
    1,
    keywords: ['搜索源', '搜索目标', '默认源', '搜索', 'search', 'source'],
  ),
  const _SettingsSearchEntry(
    '关键词屏蔽',
    1,
    keywords: ['屏蔽', '过滤', '黑名单', '关键词', '敏感词', '防和谐', 'block', 'filter', 'keyword'],
  ),
  const _SettingsSearchEntry(
    '检查剪切板中的链接',
    1,
    keywords: [
      '剪贴板',
      '剪切板',
      '粘贴',
      '链接',
      '识别链接',
      '复制链接',
      'clipboard',
      'link',
      'paste',
    ],
  ),
  const _SettingsSearchEntry(
    '自动识别剪贴板 JM 号',
    1,
    keywords: [
      '车牌',
      'jm',
      '禁漫',
      '剪贴板',
      '剪切板',
      '粘贴',
      '防和谐',
      '自动识别',
      '6位',
      '7位',
      'clipboard',
      'paste',
    ],
  ),
  const _SettingsSearchEntry(
    '页面入口自定义',
    1,
    keywords: ['页面入口', '入口', '自定义页面', '导航', '页面显示', 'tabs', 'pages'],
  ),
  const _SettingsSearchEntry(
    '网络收藏页面',
    1,
    keywords: ['网络收藏', '收藏页面', '收藏夹页面', '入口', '页面'],
  ),
  const _SettingsSearchEntry(
    '探索页面',
    1,
    keywords: ['发现页', '探索', '发现', '入口', '页面', 'explore'],
  ),
  const _SettingsSearchEntry(
    '分类页面',
    1,
    keywords: ['分类', '分类页', '入口', '页面', 'category'],
  ),
  const _SettingsSearchEntry(
    '列表与封面微调',
    1,
    keywords: ['列表', '封面', '微调', '显示', '布局', '缩略图', '纯封面', 'cover', 'list'],
  ),
  const _SettingsSearchEntry(
    '漫画列表显示方式',
    1,
    keywords: ['列表模式', '连续模式', '分页模式', '翻页', '列表', 'layout', 'list'],
  ),
  const _SettingsSearchEntry(
    '完全隐藏屏蔽的作品',
    1,
    keywords: ['隐藏', '屏蔽', '屏蔽作品', '过滤', '黑名单', 'hide', 'block'],
  ),
  const _SettingsSearchEntry(
    '启用侧边翻页栏',
    1,
    keywords: ['侧边栏', '翻页栏', '侧边', '快速翻页', 'sidebar'],
  ),
  const _SettingsSearchEntry(
    '自动添加语言筛选',
    1,
    keywords: ['语言筛选', '自动筛选', '语言', '筛选', 'language', 'filter'],
  ),
  const _SettingsSearchEntry(
    '隐藏列表中的已读内容',
    1,
    keywords: ['已读', '隐藏已读', '列表', '阅读进度', '已读隐藏', 'hide', 'read'],
  ),
  const _SettingsSearchEntry(
    '隐藏的阅读进度阈值',
    1,
    keywords: ['已读阈值', '阅读进度', '进度', '隐藏', '阈值', 'threshold'],
  ),
  const _SettingsSearchEntry(
    '主页历史记录样式',
    1,
    keywords: ['历史记录', '主页历史', '封面', '纯封面', 'history', 'cover'],
  ),
  const _SettingsSearchEntry(
    '漫画块显示模式',
    1,
    keywords: ['漫画块', '显示模式', '详细', '简略', '卡片', 'grid'],
  ),
  const _SettingsSearchEntry(
    '漫画块大小',
    1,
    keywords: ['卡片大小', '漫画块', '大小', '缩放', '尺寸', 'size', 'grid'],
  ),
  const _SettingsSearchEntry(
    '漫画块缩略图布局',
    1,
    keywords: ['缩略图', '封面', '布局', '覆盖', '容纳', '裁剪', 'thumbnail', 'cover'],
  ),
  const _SettingsSearchEntry(
    '显示收藏状态',
    1,
    keywords: ['收藏状态', '收藏标记', '缩略图', '封面', 'favorite', 'bookmark'],
  ),
  const _SettingsSearchEntry(
    '显示阅读位置',
    1,
    keywords: ['阅读位置', '阅读进度', '缩略图', '封面', 'progress'],
  ),
  const _SettingsSearchEntry(
    '图片收藏大小',
    1,
    keywords: ['图片收藏', '大小', '尺寸', '收藏', 'image'],
  ),

  // --- 2：阅读设置 ---
  const _SettingsSearchEntry(
    '阅读模式',
    2,
    keywords: [
      '翻页方式',
      '阅读方向',
      '从左到右',
      '从右到左',
      '条漫',
      '双页',
      '连续',
      '漫画阅读',
      'reading mode',
      'gallery',
      'continuous',
    ],
  ),
  const _SettingsSearchEntry(
    '画面对齐方式',
    2,
    keywords: ['对齐', '居中', '靠上', '靠下', '贴边', '画面', 'align'],
  ),
  const _SettingsSearchEntry(
    '点按翻页',
    2,
    keywords: ['点击翻页', '点屏', '点按', '手势', '翻页', 'tap'],
  ),
  const _SettingsSearchEntry(
    '点按翻页动效',
    2,
    keywords: ['翻页动画', '丝滑', '缓动', '动画', '动效', '瞬切', 'animation', 'transition', 'smooth'],
  ),
  const _SettingsSearchEntry(
    '左右点击均向下一页',
    2,
    keywords: ['点击', '左右', '下一页', '单手', '翻页', 'tap'],
  ),
  const _SettingsSearchEntry(
    '反转点按翻页',
    2,
    keywords: ['反转', '反向', '点击方向', '翻页', 'reverse'],
  ),
  _SettingsSearchEntry(
    '使用音量键翻页',
    2,
    keywords: ['音量键', '音量', '按键', '翻页', 'volume'],
    visible: () => App.isAndroid || PlatformUtils.isOhos,
  ),
  const _SettingsSearchEntry(
    '自动翻页时间间隔',
    2,
    keywords: ['自动翻页', '自动播放', '间隔', '定时翻页', 'auto', 'interval'],
  ),
  const _SettingsSearchEntry(
    '宽屏时显示控制按钮',
    2,
    keywords: ['宽屏', '控制按钮', '按钮', '平板', '横屏', 'control'],
  ),
  const _SettingsSearchEntry(
    '图片预加载',
    2,
    keywords: ['预加载', '预读', '缓存', '图片加载', 'preload'],
  ),
  const _SettingsSearchEntry(
    '双击缩放',
    2,
    keywords: ['双击', '缩放', '放大', '手势', 'zoom'],
  ),
  const _SettingsSearchEntry(
    '显示页面信息',
    2,
    keywords: ['页码', '页面信息', '信息', '页数', 'page info'],
  ),
  _SettingsSearchEntry(
    '保持屏幕常亮',
    2,
    keywords: ['屏幕常亮', '常亮', '不熄屏', '亮屏', 'awake', 'screen'],
    visible: () => App.isAndroid,
  ),
  const _SettingsSearchEntry(
    '深色模式下降低图片亮度',
    2,
    keywords: ['亮度', '降低亮度', '夜间', '深色', '护眼', 'brightness'],
  ),
  _SettingsSearchEntry(
    '固定屏幕方向',
    2,
    keywords: ['屏幕方向', '横屏', '竖屏', '旋转', '锁定方向', 'orientation'],
    visible: () => App.isAndroid,
  ),
  _SettingsSearchEntry(
    '始终显示状态栏',
    2,
    keywords: ['状态栏', '显示状态栏', '系统状态栏', 'status bar'],
    visible: () => App.isMobile,
  ),
  _SettingsSearchEntry(
    '在阅读器中显示时间和电量信息',
    2,
    keywords: ['时间', '电量', '电池', '状态栏', '时钟', 'battery', 'clock'],
    visible: () => App.isMobile,
  ),
  const _SettingsSearchEntry(
    '使用深色背景',
    2,
    keywords: ['深色背景', '背景色', '黑色背景', '夜间', 'background'],
  ),
  const _SettingsSearchEntry(
    '动图播放倍速',
    2,
    keywords: ['动图', 'gif', 'webp', '倍速', '播放速度', '动画速度', '速度', '动画'],
  ),
  const _SettingsSearchEntry(
    '动图循环方式（重新加载生效）',
    2,
    keywords: ['动图', 'gif', 'webp', '循环', '单次', '播放一次', '无限循环', 'loop'],
  ),
  const _SettingsSearchEntry(
    '显示章节评论',
    2,
    keywords: ['章节评论', '评论', '显示评论', 'comment'],
  ),
  const _SettingsSearchEntry(
    '章节末尾显示评论',
    2,
    keywords: ['末尾评论', '章节评论', '评论', 'comment'],
  ),
  const _SettingsSearchEntry(
    '下载时保存章节评论',
    2,
    keywords: ['离线评论', '保存评论', '下载评论', '章节评论', '离线', 'comment'],
  ),
  const _SettingsSearchEntry(
    '管理已保存的章节评论',
    2,
    keywords: ['离线评论管理', '章节评论管理', '已保存评论', '删除评论', '评论管理', 'comment'],
  ),
  const _SettingsSearchEntry(
    '下载漫画时保存普通评论',
    2,
    keywords: ['普通评论', '漫画评论', '保存评论', '离线评论', '下载', 'comment'],
  ),
  const _SettingsSearchEntry(
    '管理已保存的普通评论',
    2,
    keywords: ['普通评论管理', '漫画评论管理', '已保存评论', '删除评论', '评论管理', 'comment'],
  ),
  const _SettingsSearchEntry(
    '图像增强',
    2,
    keywords: ['锐化', '清晰度', '画质', '增强', '滤镜', '图像处理', 'sharpen', 'enhance'],
  ),
  const _SettingsSearchEntry(
    '锐化强度',
    2,
    keywords: ['锐化', '清晰', '画质', '增强', 'sharpen'],
  ),
  const _SettingsSearchEntry(
    '清晰度',
    2,
    keywords: ['清晰', '锐化', '画质', '增强', 'clarity'],
  ),
  const _SettingsSearchEntry(
    '对比度',
    2,
    keywords: ['对比', '画质', '增强', 'contrast'],
  ),
  const _SettingsSearchEntry(
    '色彩鲜艳度',
    2,
    keywords: ['鲜艳', '色彩', '饱和度', '滤镜', '增强', 'vibrance', 'color'],
  ),

  // --- 3：收藏与历史 ---
  const _SettingsSearchEntry(
    '快速收藏',
    3,
    keywords: ['快速收藏', '长按收藏', '快捷收藏', '收藏', 'folder', 'quick'],
  ),
  const _SettingsSearchEntry(
    '新收藏添加至',
    3,
    keywords: ['收藏位置', '添加收藏', '收藏夹', '最前', '最后', '排序', 'favorite'],
  ),
  const _SettingsSearchEntry(
    '阅读后移动本地收藏至',
    3,
    keywords: ['阅读后移动', '收藏排序', '本地收藏', '移动收藏', '最前', '最后', 'favorite'],
  ),
  const _SettingsSearchEntry(
    '点击漫画时',
    3,
    keywords: ['点击行为', '点击漫画', '打开方式', '查看信息', '阅读', 'click'],
  ),
  const _SettingsSearchEntry(
    '下拉更新拉取页数',
    3,
    keywords: ['下拉更新', '更新页数', '拉取页数', '刷新', '收藏更新', 'sync', 'update'],
  ),
  const _SettingsSearchEntry(
    '排序方式',
    3,
    keywords: ['收藏排序', '排序', '按收藏数', '按页数', '本地收藏排序', 'sort'],
  ),
  const _SettingsSearchEntry(
    '按最新收藏更新页数',
    3,
    keywords: ['自动同步收藏更新', '收藏更新', '更新页数', '同步收藏', '最新收藏', 'sync', 'update'],
  ),
  const _SettingsSearchEntry(
    '筛选与排序',
    3,
    keywords: ['筛选', '排序', '过滤', '本地收藏', 'filter', 'sort'],
  ),

  // --- 4：漫画源 ---
  const _SettingsSearchEntry(
    '漫画源',
    4,
    keywords: ['源', '漫画源管理', '插件', '扩展', 'source', 'extension'],
  ),
  const _SettingsSearchEntry(
    '添加漫画源',
    4,
    keywords: ['添加源', '安装源', '新增漫画源', '导入源', 'add', 'source'],
  ),
  const _SettingsSearchEntry(
    '仓库地址',
    4,
    keywords: ['源仓库', '仓库', '来源库', 'repo', 'repository', 'github'],
  ),
  const _SettingsSearchEntry(
    '常用漫画源(github)',
    4,
    keywords: ['常用源', '漫画源列表', 'github', 'source'],
  ),
  const _SettingsSearchEntry(
    '源状态',
    4,
    keywords: ['源状态检查', '源体检', '健康检查', '状态', 'source health'],
  ),
  const _SettingsSearchEntry(
    '自动更新源与分流',
    4,
    keywords: ['自动更新', '源更新', '分流', '自动更新源', 'update'],
  ),
  const _SettingsSearchEntry(
    '深度体检',
    4,
    keywords: ['体检', '深度检查', '源检查', '诊断', 'health check'],
  ),
  const _SettingsSearchEntry(
    '回退上一版本',
    4,
    keywords: ['回退', '上一版本', '恢复旧版', '脚本回退', '回滚', 'rollback'],
  ),

  // --- 5：AI 翻译 ---
  const _SettingsSearchEntry(
    'AI 翻译',
    5,
    keywords: ['ai翻译', '翻译', '机翻', '汉化', 'translate', 'llm', 'ocr'],
  ),
  const _SettingsSearchEntry(
    'AI 翻译怎么用',
    5,
    keywords: ['翻译帮助', '使用说明', '教程', '帮助', 'guide', 'help'],
  ),
  const _SettingsSearchEntry(
    '阅读时翻译页面',
    5,
    keywords: ['页面翻译', '翻译页面', '阅读翻译', '实时翻译', 'translate'],
  ),
  const _SettingsSearchEntry(
    'LLM 服务商',
    5,
    keywords: ['服务商', 'api', 'api key', '模型服务', 'openai', '谷歌翻译', '端点', 'provider'],
  ),
  const _SettingsSearchEntry(
    '翻译提示词',
    5,
    keywords: ['提示词', '翻译指令', '系统提示词', 'prompt'],
  ),
  const _SettingsSearchEntry(
    '测试翻译',
    5,
    keywords: ['测试', '翻译测试', '检测端点', 'api', 'test'],
  ),
  const _SettingsSearchEntry(
    '源语言',
    5,
    keywords: ['原语言', '来源语言', '识别语言', '语言', 'source language'],
  ),
  const _SettingsSearchEntry(
    '目标语言',
    5,
    keywords: ['译文语言', '目标', '翻译成', '语言', 'target language'],
  ),
  const _SettingsSearchEntry(
    '自定义语言',
    5,
    keywords: ['添加语言', '自定义', '语言列表', 'language'],
  ),
  const _SettingsSearchEntry(
    '性能模式',
    5,
    keywords: ['省电', '均衡', '极速', '性能', '速度', 'performance'],
  ),
  const _SettingsSearchEntry(
    '高级设置',
    5,
    keywords: ['高级', '并发', '设置', 'advanced'],
  ),
  const _SettingsSearchEntry(
    '文字消除',
    5,
    keywords: ['消除原文', '去字', '擦除', '文字消除', 'inpaint'],
  ),
  const _SettingsSearchEntry(
    '预翻译每次请求合并页数',
    5,
    keywords: ['预翻译', '合并页数', '批量', 'batch'],
  ),
  const _SettingsSearchEntry(
    'OCR 并行数（0 = 自动）',
    5,
    keywords: ['ocr', '并行', '并发', '识别线程', 'worker'],
  ),
  const _SettingsSearchEntry(
    '图片下载并发数',
    5,
    keywords: ['图片下载', '并发', '下载线程', 'download'],
  ),
  const _SettingsSearchEntry(
    '翻译请求并发数',
    5,
    keywords: ['翻译并发', '请求并发', '并发', 'api', 'concurrency'],
  ),
  const _SettingsSearchEntry(
    '翻译模型',
    5,
    keywords: ['ocr模型', '识别模型', '模型下载', '离线模型', 'model', 'ocr'],
  ),
  const _SettingsSearchEntry(
    '清除翻译结果',
    5,
    keywords: ['清缓存', '翻译缓存', '清除翻译', '删除翻译', 'cache', 'cleanup'],
  ),
  const _SettingsSearchEntry(
    '自定义翻译脚本',
    5,
    keywords: ['翻译脚本', '脚本', '自定义脚本', 'javascript', 'script'],
  ),
  const _SettingsSearchEntry(
    'LLM 模型',
    5,
    keywords: ['模型选择', '选择模型', 'llm', 'model'],
  ),
  const _SettingsSearchEntry(
    '选择模型',
    5,
    keywords: ['模型列表', '选择模型', 'model'],
  ),
  const _SettingsSearchEntry(
    '模型下载源',
    5,
    keywords: ['模型源', '下载源', '模型下载', 'model'],
  ),
  const _SettingsSearchEntry(
    '模型占用空间',
    5,
    keywords: ['模型大小', '占用空间', '存储', 'model'],
  ),
  const _SettingsSearchEntry(
    '提示词格式',
    5,
    keywords: ['提示词', '格式', 'prompt'],
  ),
  const _SettingsSearchEntry(
    '文字检测模型',
    5,
    keywords: ['检测模型', 'ocr', '文字检测', 'model'],
  ),

  // --- 6：存储、下载与同步 ---
  const _SettingsSearchEntry(
    '本地漫画的存储路径',
    6,
    keywords: ['下载路径', '存储路径', '漫画路径', '保存位置', '目录', 'path', 'storage'],
  ),
  _SettingsSearchEntry(
    '设置下载目录',
    6,
    keywords: ['下载目录', '下载路径', '修改路径', '选择目录', '文件夹', 'download', 'path'],
    visible: () => App.isDesktop || App.isAndroid,
  ),
  const _SettingsSearchEntry(
    '下载线程数',
    6,
    keywords: ['线程', '下载线程', '并发下载', '并行下载', '下载速度', 'thread', 'download'],
  ),
  const _SettingsSearchEntry(
    '缓存大小',
    6,
    keywords: ['缓存', '空间', '占用', '缓存大小', 'cache', 'storage'],
  ),
  const _SettingsSearchEntry(
    '清除缓存',
    6,
    keywords: ['清缓存', '清理缓存', '删除缓存', '释放空间', 'cache', 'clear'],
  ),
  const _SettingsSearchEntry(
    '缓存限制',
    6,
    keywords: ['缓存上限', '自动清理', '清理限制', '缓存大小限制', '限制', 'cache', 'limit'],
  ),
  const _SettingsSearchEntry(
    '设置缓存限制',
    6,
    keywords: ['缓存上限', '自动清理限制', '缓存限制', 'cache', 'limit'],
  ),
  _SettingsSearchEntry(
    '文件管理器',
    6,
    keywords: ['文件管理', '浏览文件', '私有目录', '文件夹', 'file manager', 'files'],
    visible: () => App.isMobile || App.isDesktop,
  ),
  const _SettingsSearchEntry(
    '删除所有数据',
    6,
    keywords: ['清空所有数据', '清空数据', '重置应用', '恢复出厂', '删除数据', 'clear', 'reset'],
  ),
  const _SettingsSearchEntry(
    '导出用户数据',
    6,
    keywords: ['导出数据', '备份', '导出备份', '数据迁移', '导出', 'backup', 'export'],
  ),
  const _SettingsSearchEntry(
    '导入用户数据',
    6,
    keywords: ['导入数据', '恢复备份', '数据迁移', '导入', '迁移', 'import', 'restore'],
  ),
  const _SettingsSearchEntry(
    '数据同步',
    6,
    keywords: ['云同步', 'webdav', '同步', '备份', '云备份', 'sync', 'cloud'],
  ),
  const _SettingsSearchEntry(
    '从 WebDAV 恢复',
    6,
    keywords: ['webdav', '恢复', '云恢复', '迁移', 'restore', 'webdav'],
  ),
  const _SettingsSearchEntry(
    '选择本地备份',
    6,
    keywords: ['本地备份', '导入备份', '恢复', '迁移', 'backup', 'import'],
  ),
  const _SettingsSearchEntry(
    '自动同步数据',
    6,
    keywords: ['自动同步', '同步', '云同步', 'webdav', 'auto sync'],
  ),
  const _SettingsSearchEntry(
    '跳过同步字段',
    6,
    keywords: ['跳过同步', '同步排除', '不同步', '字段', 'skip', 'sync'],
  ),
  const _SettingsSearchEntry(
    '从文件补导历史搜索',
    6,
    keywords: ['历史搜索', '补导', '搜索历史', '导入历史', '迁移', 'search history'],
  ),
  const _SettingsSearchEntry(
    'App数据目录',
    6,
    keywords: ['数据目录', '应用目录', '存储路径', '目录', 'app data'],
  ),
  const _SettingsSearchEntry(
    '转移数据',
    6,
    keywords: ['迁移数据', '转移', '移动数据', 'transfer', 'migrate'],
  ),
  _SettingsSearchEntry(
    '允许储存权限',
    6,
    keywords: ['存储权限', '储存权限', '文件权限', '权限', 'storage permission'],
    visible: () => App.isAndroid,
  ),

  // --- 7：网络与安全 ---
  const _SettingsSearchEntry(
    '网络诊断',
    7,
    keywords: ['网络检测', '诊断', '网络状态', '连接测试', 'jm线路', 'network'],
  ),
  const _SettingsSearchEntry(
    'JM 线路',
    7,
    keywords: ['jm', '禁漫线路', '线路', '线路选择', '延迟', '选优', 'jm line'],
  ),
  const _SettingsSearchEntry(
    '重新选优',
    7,
    keywords: ['重新选择', '选优', '线路优化', '重新测速', '延迟', 'optimize'],
  ),
  const _SettingsSearchEntry(
    '代理设置',
    7,
    keywords: [
      '代理',
      '梯子',
      '翻墙',
      '直连',
      '系统代理',
      '手动代理',
      'vpn',
      'socks',
      'http',
      'proxy',
    ],
  ),
  const _SettingsSearchEntry(
    '需要身份验证',
    7,
    keywords: [
      '应用锁',
      '锁屏',
      '指纹',
      '密码',
      '隐私',
      '身份验证',
      '生物识别',
      'biometric',
      'fingerprint',
      'password',
      'lock',
      'privacy',
    ],
  ),
  _SettingsSearchEntry(
    '阻止屏幕截图',
    7,
    keywords: ['截屏', '截图', '录屏', '禁止截图', '防截屏', 'screenshot', 'privacy'],
    visible: () => App.isAndroid,
  ),
  _SettingsSearchEntry(
    '忽略电池优化',
    7,
    keywords: ['电池优化', '后台运行', '省电', '保活', 'battery', 'background'],
    visible: () => App.isAndroid,
  ),
  _SettingsSearchEntry(
    '应用链接',
    7,
    keywords: ['深度链接', 'deeplink', '链接', '打开方式', 'app link'],
    visible: () => App.isAndroid,
  ),
  const _SettingsSearchEntry(
    'Hosts',
    7,
    keywords: ['hosts', 'dns', '域名', 'hosts规则', '已废弃', 'deprecated'],
  ),
  const _SettingsSearchEntry(
    '高级 / 已废弃',
    7,
    keywords: ['高级', '已废弃', 'hosts', '实验性', '旧功能'],
  ),
  const _SettingsSearchEntry(
    '规则',
    7,
    keywords: ['规则', 'rule', 'rule.json', 'hosts', '代理规则'],
  ),

  // --- 8：关于与诊断 ---
  const _SettingsSearchEntry(
    '检查更新',
    8,
    keywords: ['更新', '版本', '升级', '新版本', 'update', 'version'],
  ),
  const _SettingsSearchEntry(
    '启动时检查更新',
    8,
    keywords: ['自动检查更新', '启动检查', '更新', 'update'],
  ),
  const _SettingsSearchEntry(
    '历史版本',
    8,
    keywords: ['版本历史', '更新日志', '旧版本', 'release notes', 'history'],
  ),
  const _SettingsSearchEntry(
    '使用方法',
    8,
    keywords: ['使用说明', '教程', '帮助', '指南', '怎么用', 'guide', 'help', 'manual'],
  ),
  const _SettingsSearchEntry(
    '开源许可证',
    8,
    keywords: ['许可证', '开源', 'license', 'licenses'],
  ),
  const _SettingsSearchEntry(
    '项目地址',
    8,
    keywords: ['仓库', 'github', '源码', '项目主页', 'repo', 'source'],
  ),
  const _SettingsSearchEntry(
    '问题反馈 (Github)',
    8,
    keywords: ['反馈', '问题', 'bug', 'issue', 'github'],
  ),
  const _SettingsSearchEntry(
    '用户协议与免责声明',
    8,
    keywords: ['用户协议', '免责声明', '隐私政策', '协议', 'disclaimer', 'agreement'],
  ),
  const _SettingsSearchEntry(
    '应用日志',
    8,
    keywords: ['日志', '运行日志', '报错', '错误', '诊断', 'log', 'logs', 'crash', 'error', 'diagnostics'],
  ),
  const _SettingsSearchEntry(
    'Debug',
    8,
    keywords: ['调试', '调试工具', '排查', 'debug', '开发'],
  ),
  const _SettingsSearchEntry(
    '重新加载配置文件',
    8,
    keywords: ['重载', '重新加载', '配置', '刷新配置', 'reload'],
  ),
  const _SettingsSearchEntry(
    '打开日志',
    8,
    keywords: ['日志', '查看日志', '报错', 'log', 'open log'],
  ),
  const _SettingsSearchEntry(
    '忽略证书错误',
    8,
    keywords: ['证书', 'ssl', 'tls', '证书错误', '忽略证书'],
  ),
  const _SettingsSearchEntry(
    'JS Evaluator',
    8,
    keywords: ['js', 'javascript', '求值器', 'js 求值器', '脚本', 'eval'],
  ),
];

/// 返回匹配 [query] 的条目（对本地化标题、英文源字符串、分类名称和关键词做
/// 不区分大小写的子串匹配）。
List<_SettingsSearchEntry> _matchSettingsSearch(
  String query, {
  Iterable<_SettingsSearchEntry>? entries,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final result = <_SettingsSearchEntry>[];
  for (final e in entries ?? _settingsSearchIndex) {
    if (e.visible != null && !e.visible!()) continue;
    if (_settingsEntryMatches(e, q)) result.add(e);
  }
  return result;
}

/// 用 [q] 匹配英文源字符串 [english] 对应的中文源字符串。搜索索引使用源字符
/// 串标题，而用户通常用中文搜索，这里做反向查找以打通两者。
bool _matchesZh(String english, String q) {
  final zh = AppTranslation.zhSource(english);
  return zh != null && zh.toLowerCase().contains(q);
}

bool _settingsEntryMatches(_SettingsSearchEntry e, String q) {
  if (e.title.toLowerCase().contains(q)) return true;
  if (e.title.tl.toLowerCase().contains(q)) return true;
  if (_matchesZh(e.title, q)) return true;
  if (_matchesZh(e.targetTitle, q)) return true;
  final section = e.section;
  if (section != null &&
      (section.toLowerCase().contains(q) ||
          section.tl.toLowerCase().contains(q) ||
          _matchesZh(section, q))) {
    return true;
  }
  final catName = categories[_picaCategory(e.category)];
  if (catName.toLowerCase().contains(q) || catName.tl.toLowerCase().contains(q)) {
    return true;
  }
  for (final k in e.keywords) {
    if (k.toLowerCase().contains(q) ||
        k.tl.toLowerCase().contains(q) ||
        _matchesZh(k, q)) {
      return true;
    }
  }
  return false;
}

/// 查询激活时，构建替换分类列表显示的搜索结果列表。选中条目会携带其路由与
/// 聚焦目标。
Widget _buildSettingsSearchResults(
  BuildContext context,
  String query,
  void Function(_SettingsSearchEntry entry) onOpen, {
  Iterable<_SettingsSearchEntry>? entries,
}) {
  final results = _matchSettingsSearch(query, entries: entries);
  if (results.isEmpty) {
    return Center(
      child: Text("没有匹配的设置".tl, style: ts.s14),
    ).paddingTop(32);
  }
  return ListView.builder(
    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
    itemCount: results.length,
    itemBuilder: (context, index) {
      final e = results[index];
      return ListTile(
        key: ValueKey('settings-result-${e.title}'),
        leading: Icon(icons[_picaCategory(e.category)]),
        title: Text(e.title.tl),
        subtitle: Text(e.path),
        onTap: () => onOpen(e),
      );
    },
  );
}
