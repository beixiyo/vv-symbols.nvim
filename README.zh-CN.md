<div align="center">
  <h1>vv-symbols.nvim</h1>
  <p><a href="./README.md">English</a> | 中文</p>
  <p>想要我的 Neovim 配置？查看 <a href="https://github.com/beixiyo/dotfiles">dotfiles</a></p>
  <em>基于 LSP 的符号树、引用计数与位置列表</em>
  <p>
    <img src="https://img.shields.io/badge/Neovim-0.12+-57A143?style=flat-square&logo=neovim&logoColor=white" alt="Neovim 0.12+" />
    <img src="https://img.shields.io/badge/Lua-2C2D72?style=flat-square&logo=lua&logoColor=white" alt="Lua" />
  </p>
</div>

## 演示

<table align="center">
  <tr>
    <td align="center"><a href="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/symbols.png">符号树<br><img src="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/symbols.png" alt="符号树" width="500"></a></td>
    <td align="center"><a href="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/references-count.png">引用计数<br><img src="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/references-count.png" alt="引用计数" width="500"></a></td>
  </tr>
  <tr>
    <td align="center"><a href="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/references.png">引用列表<br><img src="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/references.png" alt="引用列表" width="500"></a></td>
    <td align="center"><a href="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/preview.png">浮窗预览<br><img src="https://github.com/beixiyo/vv-symbols.nvim/releases/download/assets-2026-09-30/preview.png" alt="浮窗预览" width="500"></a></td>
  </tr>
</table>

## 为什么替代 Trouble

- Trouble 连续调整窗口大小会卡住，需要切换窗口才能恢复
- 缺少按名称、路径和符号类型交互筛选的完整流程
- 无法直接在源码中查看函数引用数量

vv-symbols 将符号、引用、定义、实现、诊断、quickfix 和 loclist 整合到同一个侧栏，不依赖 Trouble

## 功能

- 符号树支持名称与类型筛选，可快速切换为仅显示函数（类也算可调用）
- 位置列表按文件分组，自动压缩长路径、去除代码两侧空白，保留 Tree-sitter 语法高亮
- 移动列表光标实时预览源码，确认跳转或退出时恢复原位置
- `gp` 浮窗预览光标符号的 LSP 位置（`require('vv-symbols').peek()`）：类型名上看声明体，其余先看实现、无结果或查询失败时看定义；多结果 ]p / [p 切换，Enter 确认跳转。`gp` 由插件在 LSP attach 时注册为 buffer-local 键（会覆盖内置 `gp`），可通过 `peek.keys` 改键或禁用
- 源码中显示引用数量，可放在符号上方或行末；默认所有导出符号（含变量/常量）都显示，`callable_only = true` 可仅限函数等可调用符号
- 导出识别覆盖 `export function/class/const`、再导出子句与默认导出。导出类本身计入引用目标（通过 `new` 调用），类成员属于类内部 API，不算模块导出；变量赋值的箭头函数与函数表达式均可识别，包括 `memo(() => …)` 这类具名调用包装（方法调用如 `list.map(() => …)` 不算）
- 固定底部快捷键提示，支持方向键、折叠操作和 `g?` 帮助
- 默认接管原生 quickfix / loclist 窗口：`:copen`、`:lopen` 等打开的原生窗口会被关闭，改在侧栏展示，loclist 绑定所属代码窗口；`quickfix.replace_native = false` 可关闭
- VS Code 式 Ctrl+左键跳转定义（与 `locations({ method = 'definition' })` 同一实现，单结果直接跳、多结果进列表），按住 Ctrl 悬停时给标识符加下划线；只在有 definition 能力 LSP 的普通文件窗口拦截，`mouse = false` 可关闭

## 安装与配置

要求 Neovim 0.12+、`vv-utils.nvim` 和对应语言的 LSP。源码高亮需要对应的 Tree-sitter parser；Lua 文档注释还需要 `luadoc` parser 与查询文件

在 LazyVim 的 `lua/plugins/` 中添加文件，或将以下声明放入 lazy.nvim 的插件列表：

```lua
return {
  {
    'beixiyo/vv-symbols.nvim',
    dependencies = {
      'beixiyo/vv-utils.nvim',
      'beixiyo/vv-icons.nvim', -- 可选，统一图标风格
    },
    opts = {
      panel = {
        width = 42,           -- 初始宽度，手动 resize 后保留新宽度
        position = 'left',    -- 'left' / 'right'
        preview = true,       -- 移动光标时预览源码
        focus_mode = true,    -- 多分屏时在临时标签页显示面板和源码
      },
      filter = {
        mode = 'subseq',      -- 子序列；也支持 'fixed' 子串、'regex' 正则
        kinds = false,       -- 不限制类型；如 { 'Function' } 仅显示函数
        debounce_ms = 150,    -- 输入筛选防抖
      },
      lens = {
        enabled = true,      -- 显示引用计数；关闭后停止自动引用查询
        scope = 'exported',  -- 'exported' / 'all'；导出识别支持 JS/TS/TSX，
                            --   其它语言仅顶层可调用符号视为模块 API（如 Lua 的 local 函数会计入）
        callable_only = false, -- true 时仅函数等可调用符号计数（「其它语言顶层豁免」本就只对可调用符号生效）
        ft_ignore = { 'css', 'scss', 'less' }, -- 不显示引用计数的 filetype
        position = 'eol',    -- 'eol' 定义行末 / 'above' 符号上方虚拟行
        label = 'refs',      -- 计数标签文案，或 fun(count) 处理单复数；lens 与面板共用
        -- filter = function(node) return node.name ~= 'internal' end,
        -- filter 在 callable 与 scope 之后追加筛选；其他语言可搭配 scope = 'all'
      },
      peek = {
        -- 宽高来源：'content' 按内容自适应，下面两个比例只作上限（高度不低于半屏）
        -- 'screen' 直接按比例作为实际宽高；比例基准都是整个 editor（终端）
        size = 'screen',
        width_ratio = 0.8,   -- 占 editor 列数比例
        height_ratio = 0.75, -- 占 editor 可用行数比例
        border = 'rounded',  -- 浮窗边框
        -- peek() 未传 method 时的查询方法：'auto' 在类型名（interface/type/enum 等语义 token）上查 definition，
        -- 其余先查 implementation，结果为空或查询失败时回退 definition；也可固定为 'definition' / 'implementation' 等
        method = 'auto',
        -- 快捷键：trigger 在 LSP attach 的普通文件 buffer 上注册（buffer-local，会覆盖内置 gp）；
        -- confirm / jump / next / prev 作用于浮窗内。逐项 false 禁用，keys = false 全部禁用
        -- definition 等位置方法键也只在浮窗内注册：浮窗是无 LSP 的快照，这些键对光标符号再次查询并替换预览内容，
        -- 无结果时保留当前预览；浮窗内的 trigger 按 method 再次预览
        keys = {
          trigger = 'gp', confirm = '<CR>', jump = 'gf', next = ']p', prev = '[p',
          definition = 'gd', declaration = 'gD', references = 'grr', implementation = 'gri', type_definition = 'grt',
        },
      },
      locations = {
        jump_single_result = true, -- 单个定义/引用/实现等直接跳转；零结果静默结束
        -- 位置列表（grr 等）与 peek 的 references 是否包含声明；nil 跟随 references.include_declaration
        -- 只影响 references 请求，不影响 lens 计数。true 与 VS Code Find All References 一致：
        -- TypeScript 下会同时列出定义与 import 行
        include_declaration = nil,
      },
      -- Ctrl+鼠标；mouse = false 全部关闭
      mouse = {
        -- 普通模式 Ctrl+左键跳转定义。true 调用 locations({ method = 'definition' })；
        -- 也可传 function(ctx) ... end 自定义跳转（ctx = { buf, win }，回调前已切窗并把光标放在点击处）
        goto_definition = true,
        -- 按住 Ctrl 移动鼠标时给标识符加下划线（VVSymbolsLink）；只按 'iskeyword' 算范围，不发 LSP 请求
        -- 'mousemoveevent' 关闭时会打开它，disable 时按所有权关回
        underline = true,
      },
      quickfix = {
        -- 原生 quickfix/loclist 窗口打开时关闭它，回到所属代码窗口改开侧栏；
        -- 所属窗口无效或本身是 quickfix 时不接管
        replace_native = true,
      },
      references = {
        concurrency = 4,           -- 自动引用查询的最大并发数
        max_symbols = 200,         -- 自动计数的符号上限
        include_declaration = false, -- lens 引用计数不包含声明位置；位置列表未设 locations.include_declaration 时跟随
      },
      timing = {
        debounce_ms = 250,   -- 源码编辑后重新分析的防抖
        timeout_ms = 3000,   -- LSP 请求超时
      },
      max_lines = 5000,      -- 超过此行数的文件不自动分析
      -- keymaps = { ['/'] = false, s = 'filter' }, -- 覆盖面板键位，false 禁用
    },
    keys = {
      { 'go', '<cmd>VVSymbolsToggle<cr>', desc = '符号树' },
      { 'grr', '<cmd>VVSymbolsReferences<cr>', desc = '引用' },
      { 'gd', function() require('vv-symbols').locations({ method = 'definition' }) end, desc = '定义' },
      { 'gri', function() require('vv-symbols').locations({ method = 'implementation' }) end, desc = '实现' },
      { 'grt', function() require('vv-symbols').locations({ method = 'type_definition' }) end, desc = '类型定义' },
      { '<leader>xx', '<cmd>VVSymbolsDiagnostics<cr>', desc = '工作区诊断' },
    },
  },
}
```

### 折叠行上的引用计数（nvim-ufo）

折起行由折叠插件接管渲染，行末计数会随折叠消失。可通过公共查询自行拼回折起行：

```lua
require('vv-symbols').reference_chunks(buf, lnum)
-- ready 结果返回 { {图标, 'VVSymbolsReferenceIcon'}, {数字, 'VVSymbolsReferenceCount'}, {' refs', 'VVSymbolsLens'} }
-- 其它状态返回 nil
```

nvim-ufo 用户可配置 `fold_virt_text_handler` 拼接 chunks（ufo 更新循环会重渲染已闭合折叠行，迟到的计数会自动刷新）
完整可用的 handler 见我的 dotfiles：
[`.config/nvim/lua/plugins/specs/ui/ufo.lua`](https://github.com/beixiyo/dotfiles/blob/main/.config/nvim/lua/plugins/specs/ui/ufo.lua)

## 面板操作

| 键 | 动作 |
|---|---|
| `j/k`、`↑/↓`、`Ctrl-N/P` | 移动并预览，跳过已展开的文件标题 |
| `h/←` | 折叠当前节点或所属文件 |
| `l/→` | 展开并进入首个结果；在结果上进入源码 |
| `Enter` | 确认跳转，保留侧栏 |
| `gf` | 确认跳转并关闭侧栏 |
| `q/Esc` | 有上级符号树时返回，否则退出；退出时未确认的预览恢复原位置 |
| `Tab` | 切换折叠 |
| `zR/zM` | 全部展开/折叠 |
| `/` | 输入筛选 |
| `t` | 符号树筛选类型；诊断列表筛选严重程度 |
| `F` | 符号树切换仅函数/全部类型 |
| `R` | 查看所选符号的引用 |
| `Backspace` | 从符号树进入引用列表后，返回原符号树 |
| `c` | 清除筛选 |
| `r` | 刷新当前列表 |
| `g?` | 查看当前视图可用的快捷键 |

直接使用 `grr` 打开的列表没有返回上级操作。底部提示与帮助只显示当前视图可用的键位，并跟随自定义映射

## 筛选

符号树匹配符号名；位置列表匹配文件路径、结果代码行和诊断消息，不搜索整个文件。路径匹配时保留该文件的全部结果，否则只保留匹配行；类型或严重程度条件仍然生效

输入框中，`Shift-Tab` 切换匹配模式，`Ctrl-N/P` 移动结果，`Enter` 接受筛选，`Esc` 恢复输入前的查询。非法正则保留上次有效结果；清除筛选后恢复原折叠状态

## 高亮组

全部以 `default = true` 注册，colorscheme 或用户先定义的值优先，切换主题后重新应用

| 高亮组 | 默认 |
|---|---|
| `VVSymbolsPreview` | 列表预览与 peek 的落点：链接 `CurSearch`，颜色跟随主题；想单独改用 `nvim_set_hl` 覆盖 |
| `VVSymbolsName` / `VVSymbolsKind` | 链接 `Normal` / `Type` |
| `VVSymbolsLens` | 链接 `Comment` |
| `VVSymbolsReferenceIcon` / `VVSymbolsReferenceCount` | 链接 `Special` / `VVSymbolsReferenceIcon` |
| `VVSymbolsZeroReferences` | 链接 `DiagnosticError` |
| `VVSymbolsLink` | 按住 Ctrl 悬停的可跳转标识符：链接 `Underlined` |
| `VVSymbolsReferenceMatch` | 空（列表内不标记引用范围） |

## 跳转集成

确认跳转成功后触发 `User VVSymbolsJump`，`event.data` 包含目标 `win` 和 `buf`

`peek({ buf, cursor, on_finish, before_jump })` 可从快照查询真实文档。请求结束或取消时调用 `on_finish()`，用于释放临时文档；确认时先关闭浮窗，再调用 `before_jump()`，返回 `false` 可取消跳转。返回的取消函数只作用于该次查询

## 常用命令

| 命令 | 动作 |
|---|---|
| `:VVSymbolsToggle` | 打开/关闭当前文件符号树 |
| `:VVSymbolsReferences` | 查看光标处引用 |
| `:VVSymbolsPeek` | 浮窗预览光标符号的 LSP 位置（方法见 `peek.method`） |
| `:VVSymbolsDiagnostics` | 查看工作区诊断 |
| `:VVSymbolsQuickfix` | 查看 quickfix |
| `:VVSymbolsLoclist` | 查看当前窗口 loclist |
| `:VVSymbolsRefresh` | 刷新列表与引用计数 |
| `:VVSymbolsLensEnable` / `:VVSymbolsLensDisable` | 开启/关闭源码引用提示 |

更多 API 与配置类型见 [config.lua](lua/vv-symbols/config.lua) 和 [init.lua](lua/vv-symbols/init.lua)

## 开发测试

```sh
./tests/run.sh [literal-filter]
```

要求 Unix-like 系统、Neovim 0.12+、Git、POSIX shell 和已有的 `vv-utils.nvim` 源码；可用 `VV_UTILS`、`NVIM_BIN` 覆盖发现与可执行文件。完整套件需要已有的 `vv-splits.nvim` 源码（`VV_TEST_SPLITS`，仅测试依赖）和 `lua`、`luadoc`、`typescript`、`tsx` parser；可用 `VV_TEST_PARSERS` 或 `VV_TEST_SITE` 指定 runtime 根。高亮查询须包含 `lua`、`luadoc`、`typescript`、`tsx` 及继承的 `ecma` / `jsx`，还需 Lua 的 LuaDoc 注入查询；从 site 或已有 nvim-treesitter 源码接入（可用 `VV_TEST_QUERIES` 覆盖）。Fixture 不需要语言服务器

共享入口使用隔离 child，不加载个人配置。依赖发现、CI 检出与隔离契约见 [共享测试说明](https://github.com/beixiyo/vv-utils.nvim/blob/main/dev/test/README.zh-CN.md)。Headless 不替代真实 TUI 验证；CI 需设置外层 job timeout
