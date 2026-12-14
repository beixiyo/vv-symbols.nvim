-- 公共 facade 与当前文档会话：拥有事件、请求、刷新和 UI 的完整生命周期
local Async = require('vv-utils.async')
local Timer = require('vv-utils.timer')
local Config = require('vv-symbols.config')
local Model = require('vv-symbols.model')
local Lsp = require('vv-symbols.lsp')
local References = require('vv-symbols.references')
local Lens = require('vv-symbols.lens')
local Panel = require('vv-symbols.panel')
local Lists = require('vv-symbols.lists')
local Peek = require('vv-symbols.peek')
local Highlights = require('vv-symbols.highlights')
local NativeQf = require('vv-symbols.native_qf')
local Mouse = require('vv-symbols.mouse')
local M = {}
local config = Config.normalize()
local enabled = false
local trigger_bufs = {} ---@type table<integer, string> 已注册 peek 触发键的 buffer → lhs
local lens_enabled = true
local session, view, group, lists
local refresh_session

local function eligible(buf)
  return buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == ''
end

---buf 是否显示引用计数
---@param buf integer
local function lens_for(buf)
  if not lens_enabled then return false end
  -- 防抖回调触发时 buffer 可能已被删除：读不到 filetype 就按未忽略处理，由后续的有效性检查收尾
  if not vim.api.nvim_buf_is_valid(buf) then return true end
  return not vim.tbl_contains(config.lens.ft_ignore, vim.bo[buf].filetype)
end

---是否需要分析 buf：要显示引用计数，或侧栏开着
---@param buf integer
local function wanted(buf)
  return enabled and (lens_for(buf) or view and view:is_open() and not (lists and lists.context))
end

local function publish(current)
  if session ~= current or not eligible(current.buf) then return end
  if view and view:is_open() and not (lists and lists.context) then view:update(current) end
  if lens_for(current.buf) then
    Lens.render({
      buf = current.buf,
      nodes = current.nodes,
      results = current.results,
      format = config.lens.format,
      label = config.lens.label,
      position = config.lens.position,
      scope = config.lens.scope,
      callable_only = config.lens.callable_only,
      filter = config.lens.filter,
    })
  end
end

local function release_session()
  local old = session
  session = nil
  if not old then return end
  old.scope:dispose()
  old.cancel_debounce()
  Lens.clear(old.buf)
end

local function invalidate(current)
  current.scope:cancel()
  current.revision = current.revision + 1
  current.nodes, current.results = {}, {}
  current.status, current.error = 'loading', nil
  current.tick = nil
  Lens.clear(current.buf)
end

local function source(buf)
  if session and session.buf == buf then return session end
  release_session()
  local current = {
    buf = buf,
    nodes = {},
    results = {},
    status = 'loading',
    revision = 0,
    scope = Async.scope({ cancel_previous = true }),
  }
  current.debounce, current.cancel_debounce = Timer.debounce(function(revision)
    if session == current and current.revision == revision and wanted(current.buf) then refresh_session(current) end
  end, config.timing.debounce_ms)
  session = current
  return current
end

refresh_session = function(current)
  if session ~= current or not eligible(current.buf) then return end
  invalidate(current)
  current.tick = vim.api.nvim_buf_get_changedtick(current.buf)
  if vim.api.nvim_buf_line_count(current.buf) > config.max_lines then
    current.status, current.error =
      'error', ('Document exceeds %d lines; raise max_lines to analyze'):format(config.max_lines)
    publish(current)
    return
  end
  publish(current)
  -- 这张票据覆盖完整文档快照，包括后续引用队列，而非仅覆盖 symbols 的响应
  local request = current.scope:begin({ key = 'document' })
  local cancel_symbols, cancel_refs
  request:set_cancel(function()
    if cancel_symbols then cancel_symbols() end
    if cancel_refs then cancel_refs() end
  end)
  local function valid()
    return session == current
      and request:is_current()
      and eligible(current.buf)
      and vim.api.nvim_buf_get_changedtick(current.buf) == current.tick
  end
  cancel_symbols = Lsp.symbols({ buf = current.buf, timeout_ms = config.timing.timeout_ms }, function(err, result)
    if not valid() then return end
    if err then
      current.status, current.error = 'error', tostring(err)
      publish(current)
      return
    end
    current.nodes = Model.normalize({
      symbols = result.symbols,
      buf = current.buf,
      client_id = result.client_id,
      encoding = result.encoding,
    })
    current.status, current.error = 'ready', nil
    publish(current)

    if not lens_for(current.buf) then return end
    local targets = {}

    for _, node in ipairs(Model.flatten(current.nodes)) do
      if Lens.matches(node, config.lens) then
        targets[#targets + 1] = vim.tbl_extend('force', node, { children = {} })
      end
    end

    cancel_refs = References.start({
      buf = current.buf,
      nodes = targets,
      concurrency = config.references.concurrency,
      max_symbols = config.references.max_symbols,
      include_declaration = config.references.include_declaration,
      callable_only = config.lens.callable_only,
      timeout_ms = config.timing.timeout_ms,
      on_update = function(results)
        if not valid() then return end
        current.results = results
        publish(current)
      end,
    })
    if not request:is_current() and cancel_refs then cancel_refs() end
  end)
  if not request:is_current() and cancel_symbols then cancel_symbols() end
end

local function make_view()
  return Panel.new({
    config = config,
    on_refresh = function() M.refresh() end,
    on_references = function(node)
      if not node.uri or not node.selection_range then return end
      local buf = vim.uri_to_bufnr(node.uri)
      vim.fn.bufload(buf)
      local pos = node.selection_range.start
      local line = vim.api.nvim_buf_get_lines(buf, pos.line, pos.line + 1, false)[1] or ''
      M.locations({
        method = 'references',
        buf = buf,
        client_id = node.client_id,
        cursor = {
          line = pos.line,
          byte_col = vim.str_byteindex(line, node.encoding or 'utf-16', pos.character, false),
        },
        -- 源码可能不在任何窗口中，等待帧放在面板所选符号名后
        loading_target = view:loading_target(node),
      })
    end,
    on_back = function(buf) M.open({ buf = buf }) end,
    on_close = function()
      if lists then lists:stop() end
      -- 关闭侧栏先取消所有面板发起的工作；启用 lens 时按新快照重新分析可见源码
      release_session()
      if enabled and lens_enabled then
        vim.schedule(function()
          if enabled and lens_enabled and eligible(vim.api.nvim_get_current_buf()) then M.refresh() end
        end)
      end
    end,
  })
end

---打开当前文档符号侧栏。opts.buf 默认当前源码 buffer，focus 默认 true
---@param opts? {buf?:integer,focus?:boolean}
function M.open(opts)
  opts = opts or {}
  if not enabled then M.enable() end
  local buf = opts.buf
    or (eligible(vim.api.nvim_get_current_buf()) and vim.api.nvim_get_current_buf())
    or (session and session.buf)
  if not eligible(buf) then
    vim.notify('vv-symbols: open a source buffer first', vim.log.levels.INFO)
    return
  end
  view = view or make_view()
  local previous_filter = view.reference_mode and view.return_to_symbols and view.return_to_symbols.filter
  view.return_to_symbols = nil
  if lists then lists:stop() end
  view.reference_mode = false
  if view:is_open() and vim.api.nvim_win_get_tabpage(view.tree.win) ~= vim.api.nvim_get_current_tabpage() then
    view:close()
  end
  local original_win = vim.api.nvim_get_current_win()
  local current = source(buf)
  view:update(current)
  if previous_filter then view:set_filter(previous_filter) end
  view:open()
  local editor = view.focus and view.focus.win or original_win
  if opts.focus == false and vim.api.nvim_win_is_valid(editor) then vim.api.nvim_set_current_win(editor) end
  if not current.tick or current.tick ~= vim.api.nvim_buf_get_changedtick(buf) then refresh_session(current) end
end

---关闭符号侧栏及输入框，保留启用状态
function M.close()
  if lists then lists:stop() end
  if view then view:close() end
end
---查询侧栏实际窗口
---@return boolean
function M.is_open() return view ~= nil and view:is_open() end
---切换侧栏，参数与 open 相同
---@param opts? {buf?:integer,focus?:boolean}
function M.toggle(opts)
  if M.is_open() then
    M.close()
  else
    M.open(opts)
  end
end

---重新请求当前源码符号和引用；opts.buf 默认当前会话源码
---@param opts? {buf?:integer}
function M.refresh(opts)
  if not enabled then return end
  if lists and lists.context then
    lists:refresh()
    return
  end
  local buf = opts and opts.buf or session and session.buf or vim.api.nvim_get_current_buf()
  if eligible(buf) and wanted(buf) then refresh_session(source(buf)) end
end

---在侧栏开启名称输入
function M.filter()
  if not M.is_open() then M.open() end
  if view and view:is_open() then view:filter() end
end

---设置侧栏筛选；query 默认保持，kinds=false 清除类型限制，mode 默认保持
---@param opts {query?:string,kinds?:string[]|false,mode?:'subseq'|'fixed'|'regex'}
function M.set_filter(opts)
  if not M.is_open() then M.open() end
  if view then view:set_filter(opts) end
end

---查询源码光标下标识符的引用，参数与 locations 相同
function M.references(opts) M.locations(vim.tbl_extend('force', opts or {}, { method = 'references' })) end

local function open_list(ctx, toggle)
  if
    toggle
    and lists
    and lists.context
    and lists.context.kind == ctx.kind
    and lists.context.filter_buf == ctx.filter_buf
    and lists.context.win == ctx.win
    and vim.deep_equal(lists.context.severity, ctx.severity)
    and M.is_open()
  then
    M.close()
    return
  end
  if not enabled then M.enable() end
  if not lens_enabled then release_session() end
  view = view or make_view()
  if view:is_open() and vim.api.nvim_win_get_tabpage(view.tree.win) ~= vim.api.nvim_get_current_tabpage() then
    view:close()
  end
  lists = lists or Lists.new({ view = view, config = config })
  ctx.return_context = view.pending_return
  ctx.source_win = vim.api.nvim_get_current_win()
  if view:is_open() and ctx.source_win == view.tree.win then ctx.source_win = view.tree.source_win end
  lists:open(ctx)
end

local function source_buffer()
  local buf = vim.api.nvim_get_current_buf()
  if eligible(buf) then return buf end
  return view and view.data.buf or session and session.buf
end

---查询源码光标的 LSP 位置，默认 references；cursor 使用零基字节列
---首次结果前在 loading_target 显示等待帧，缺省为源码光标标识符末尾
---@param opts? {method?:string,buf?:integer,cursor?:table,client_id?:integer,loading_target?:VVSymbolsLoadingTarget}
function M.locations(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not eligible(buf) then return end
  local cursor = vim.api.nvim_win_get_cursor(0)
  open_list({
    kind = opts.method or 'references',
    buf = buf,
    client_id = opts.client_id,
    loading_target = opts.loading_target,
    cursor = opts.cursor or { line = cursor[1] - 1, byte_col = cursor[2] },
  })
end

---浮窗预览光标符号的 LSP 位置；method 缺省取 config.peek.method（默认 'auto'）；cursor 使用零基字节列
---浮窗内键位由 config.peek.keys 决定（默认 ]p / [p 切换，Enter 确认跳转），q/Esc 关闭
---@param opts? {method?:string,buf?:integer,cursor?:table,client_id?:integer,on_finish?:fun(),before_jump?:fun():boolean?}
---@return fun()? cancel
function M.peek(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not eligible(buf) then return end

  local win_cursor = vim.api.nvim_win_get_cursor(0)
  local cursor = opts.cursor or { line = win_cursor[1] - 1, byte_col = win_cursor[2] }
  local method, fallback_method = Peek.plan(opts.method or config.peek.method, buf, cursor)

  return Peek.open({
    on_finish = opts.on_finish,
    before_jump = opts.before_jump,
    method = method,
    fallback_method = fallback_method,
    buf = buf,
    client_id = opts.client_id,
    cursor = cursor,
    timeout_ms = config.timing.timeout_ms,
    include_declaration = config.locations.include_declaration,
    peek = config.peek,
  })
end

---显示诊断；默认整个工作区，buf=0 表示当前文件，toggle 默认 false
---@param opts? {buf?:integer,severity?:table|integer,toggle?:boolean}
function M.diagnostics(opts)
  opts = opts or {}
  local buf = opts.buf == 0 and source_buffer() or opts.buf
  open_list(
    { kind = 'diagnostics', filter_buf = buf, buf = buf or source_buffer(), severity = opts.severity },
    opts.toggle
  )
end

---显示 quickfix；toggle 默认 false
function M.quickfix(opts) open_list({ kind = 'quickfix', buf = source_buffer() }, opts and opts.toggle) end

---显示指定源码窗口的位置列表，win 默认当前窗口
function M.loclist(opts)
  opts = opts or {}
  local win = opts.win or vim.api.nvim_get_current_win()
  open_list({ kind = 'loclist', win = win, buf = vim.api.nvim_win_get_buf(win) }, opts.toggle)
end

---启用引用计数提示（默认定义行末，可配 above），并刷新当前文档
function M.enable_lens()
  lens_enabled = true
  if not enabled then M.enable() end
  local buf = source_buffer()
  if eligible(buf) then refresh_session(source(buf)) end
end
---关闭并清理引用虚拟行；无侧栏时停止分析
function M.disable_lens()
  lens_enabled = false
  Lens.clear_all()
  if not M.is_open() then
    release_session()
  elseif session then
    refresh_session(session)
  end
end

--- 查询某行定义符号的引用计数 chunks，供 ufo 折叠行等外部渲染复用
--- 折叠时 eol 幽灵文本被折叠插件接管，需由调用方把计数拼进折起行
---@param buf? integer 缺省当前 buffer
---@param lnum integer 1-based 行号
---@return table? chunks {{text, hl}, ...}；无可展示结果时返回 nil
function M.reference_chunks(buf, lnum)
  if type(lnum) ~= 'number' or lnum < 1 or lnum % 1 ~= 0 then return nil end
  buf = buf or source_buffer()
  if type(buf) ~= 'number' or not vim.api.nvim_buf_is_valid(buf) then return nil end
  local current = session
  if not current or current.buf ~= buf or type(current.nodes) ~= 'table' then return nil end

  local ok_uri, uri = pcall(vim.uri_from_bufnr, buf)
  if not ok_uri or not uri then return nil end

  local row = lnum - 1
  for _, node in ipairs(Model.flatten(current.nodes)) do
    local start = node.range and node.range.start
    if
      start
      and start.line == row
      and node.uri == uri
      and Lens.matches(node, config.lens)
    then
      local result = current.results[node.id]
      if type(result) == 'table' and result.status == 'ready' then
        return Lens.count_chunks(result, config.lens.label)
      end
      return nil
    end
  end
  return nil
end

---在 buffer 上注册 peek 触发键（buffer-local）；已注册或未配置时跳过
---@param buf integer
local function map_trigger(buf)
  local lhs = config.peek.keys and config.peek.keys.trigger
  if not lhs or trigger_bufs[buf] or not eligible(buf) then return end
  trigger_bufs[buf] = lhs
  vim.keymap.set('n', lhs, function() M.peek({ buf = buf }) end, { buffer = buf, desc = 'vv-symbols: peek' })
end

---移除全部由本插件注册的触发键；只删仍指向本插件的映射，不误删调用方后来覆盖的同名键
local function unmap_triggers()
  for buf, lhs in pairs(trigger_bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      local current = vim.fn.maparg(lhs, 'n', false, true)
      if current.buffer == 1 and current.desc == 'vv-symbols: peek' then
        pcall(vim.keymap.del, 'n', lhs, { buffer = buf })
      end
    end
  end
  trigger_bufs = {}
end

---启用事件订阅，幂等；仅按 config.peek.keys.trigger 注册 buffer-local 触发键，不注册全局快捷键
---quickfix.replace_native 为 true 时接管原生 quickfix/loclist 窗口，disable 时移除
---config.mouse 开启时安装全局 <C-LeftMouse> / <C-MouseMove> 映射（同键已有全局映射则跳过），disable 时移除
function M.enable()
  if enabled then return end
  enabled = true
  Highlights.attach()
  if config.quickfix.replace_native then
    NativeQf.attach({
      open = function(ctx)
        if ctx.kind == 'loclist' then
          M.loclist({ win = ctx.win })
        else
          M.quickfix()
        end
      end,
    })
  end

  local mouse = config.mouse
  local goto_definition = mouse and mouse.goto_definition
  Mouse.attach({
    goto_definition = goto_definition ~= false and mouse ~= false,
    underline = mouse and mouse.underline or false,
    on_definition = type(goto_definition) == 'function' and goto_definition
      or function(ctx) M.locations({ buf = ctx.buf, method = 'definition' }) end,
  })

  group = vim.api.nvim_create_augroup('VVSymbols', { clear = true })
  -- 焦点在源码时只跟随当前 buffer，避免并排分屏互相抢占唯一会话；焦点在非文件窗口
  -- （Git 面板、文件树等）时，当前 tab 内非浮动窗口可见的真实文件也可成为会话
  -- 符号侧栏在当前 tab 打开时由它驱动会话，其跨文件预览不得切源
  local function followable(buf)
    local current = vim.api.nvim_get_current_buf()
    if current == buf then return true end
    if eligible(current) then return false end
    local tab = vim.api.nvim_get_current_tabpage()

    if view and view:is_open() and vim.api.nvim_win_get_tabpage(view.tree.win) == tab then return false end

    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      if vim.api.nvim_win_get_tabpage(win) == tab and vim.api.nvim_win_get_config(win).relative == '' then
        return true
      end
    end
    return false
  end

  local function follow(ev)
    local buf = ev.buf
    vim.schedule(function()
      if not eligible(buf) or not wanted(buf) or not followable(buf) then return end
      if view and view:is_open() and view.reference_mode then return end
      local current = source(buf)
      if not current.tick or current.tick ~= vim.api.nvim_buf_get_changedtick(buf) or ev.event == 'LspAttach' then
        refresh_session(current)
      end
    end)
  end

  vim.api.nvim_create_autocmd({ 'BufEnter', 'LspAttach' }, { group = group, callback = follow })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'BufWritePost', 'LspDetach' }, {
    group = group,
    callback = function(ev)
      local current = session
      if not current or not wanted(current.buf) then return end
      if ev.buf == current.buf or ev.event == 'BufWritePost' then
        invalidate(current)
        publish(current)
        current.debounce(current.revision)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
    group = group,
    callback = function(ev)
      if session and ev.buf == session.buf then
        release_session()
        if view and view:is_open() and not (lists and lists.context) then
          view:update({ nodes = {}, results = {}, status = 'error', error = 'Source buffer closed' })
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', { group = group, callback = M.disable })
  -- peek 触发键跟随 LSP attach；enable 晚于已有 attach 时（如由 LspAttach 懒加载）补注册
  vim.api.nvim_create_autocmd('LspAttach', { group = group, callback = function(ev) map_trigger(ev.buf) end })
  vim.api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
    group = group,
    callback = function(ev) trigger_bufs[ev.buf] = nil end,
  })
  for _, client in ipairs(vim.lsp.get_clients()) do
    for buf in pairs(client.attached_buffers) do map_trigger(buf) end
  end
  follow({ buf = vim.api.nvim_get_current_buf(), event = 'enable' })
end

---关闭全部自有窗口、标记、请求和事件，幂等
function M.disable()
  enabled = false
  if group then
    vim.api.nvim_del_augroup_by_id(group)
    group = nil
  end

  Highlights.detach()
  NativeQf.detach()
  Mouse.detach()
  release_session()

  if lists then
    lists:stop()
    lists = nil
  end

  if view then
    view:close()
    view = nil
  end

  Peek.close()
  unmap_triggers()
  Lens.clear_all()
end

---归一化配置并启用插件；重复 setup 先释放旧实例
---@param opts? VVSymbolsOpts 默认值见 VVSymbolsConfig
---@param deps? VVSymbolsDeps 运行时依赖（如 state），不属于用户配置
function M.setup(opts, deps)
  local normalized = Config.normalize(opts)

  -- 派生值：合并后再赋值，由第二参数 deps 注入的 state 保持原引用
  normalized.panel.state = (deps and deps.state) or require('vv-utils.state').register('vv-symbols', 'panel')
  M.disable()
  config, lens_enabled = normalized, normalized.lens.enabled
  local commands = {
    VVSymbolsOpen = M.open,
    VVSymbolsClose = M.close,
    VVSymbolsToggle = M.toggle,
    VVSymbolsFilter = M.filter,
    VVSymbolsRefresh = M.refresh,
    VVSymbolsReferences = M.references,
    VVSymbolsPeek = M.peek,
    VVSymbolsDiagnostics = M.diagnostics,
    VVSymbolsQuickfix = M.quickfix,
    VVSymbolsLoclist = M.loclist,
    VVSymbolsLensEnable = M.enable_lens,
    VVSymbolsLensDisable = M.disable_lens,
    VVSymbolsEnable = M.enable,
    VVSymbolsDisable = M.disable,
  }
  for name, action in pairs(commands) do
    vim.api.nvim_create_user_command(name, function() action() end, { desc = 'vv-symbols: ' .. name })
  end
  M.enable()
end

---返回配置副本；运行时 lens 开关不修改配置默认值
---@return VVSymbolsConfig
function M.get_config() return vim.deepcopy(config) end

return M
