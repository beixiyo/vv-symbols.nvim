-- vv-symbols.peek — 编排 LSP 位置在 ui_peek 浮窗中的预览会话
--
-- 窗口、快照、高亮与键位机制全部由 vv-utils.ui_peek 提供；本模块只保留
-- 策略：位置请求与过期保护、多结果切换、标题文案、底部按键提示与确认跳转

local Lsp = require('vv-symbols.lsp')
local Loading = require('vv-symbols.loading')
local UiPeek = require('vv-utils.ui_peek')

local M = {}

local titles = {
  references = 'References',
  definition = 'Definitions',
  declaration = 'Declarations',
  implementation = 'Implementations',
  type_definition = 'Type definitions',
}

-- 语义 token 属于这些类型时，auto 查 definition 看声明体
local TYPE_TOKENS = { interface = true, type = true, typeParameter = true, enum = true, struct = true }

local state = nil ---@type table? { source_win, method, locations, index, encoding, client_id, request, cancel }
local revision = 0
local loading = nil ---@type vv-utils.loading.Handle? 当前请求的等待帧；浮窗出现前它是唯一反馈
local configured = nil
local drill ---@type fun(method: string) 前置声明：keys() 引用，定义依赖 M.open

local function title(location)
  local label = titles[state.method] or state.method
  local total = state.locations and #state.locations or 1
  local count = total > 1 and (' %d/%d'):format(state.index, total) or ''
  local path = vim.fn.fnamemodify(vim.uri_to_fname(location.uri), ':~:.')
  return ('%s%s · %s:%d'):format(label, count, path, location.range.start.line + 1)
end

---确认当前结果：关闭浮窗并在源窗口跳转到浮窗光标行，保留 jumplist/tagstack 语义
---跳转落点取浮窗光标当前行
local function commit()
  local active = state
  if not active or not active.locations then return end
  local location = active.locations[active.index]

  -- 浮窗快照 buffer 随 close 释放，必须先取光标再关闭
  local range = location.range
  local peek = UiPeek.current()

  if peek and vim.api.nvim_win_is_valid(peek.win) then
    local cursor = vim.api.nvim_win_get_cursor(peek.win)
    local line = vim.api.nvim_buf_get_lines(peek.buf, cursor[1] - 1, cursor[1], false)[1] or ''
    local character = vim.str_utfindex(line, active.encoding or 'utf-16', math.min(cursor[2], #line), false)
    range = {
      start = { line = cursor[1] - 1, character = character },
      ['end'] = { line = cursor[1] - 1, character = character },
    }
  end

  UiPeek.close(false)
  if not location then return end
  if vim.api.nvim_win_is_valid(active.source_win) then
    vim.api.nvim_set_current_win(active.source_win)
  end

  if active.before_jump and active.before_jump() == false then return end
  require('vv-symbols.preview').jump({ uri = location.uri, range = range }, active.encoding)
end

---快照对应的真实文档 buffer：加载并确保产生该位置的 client 已 attach，供浮窗内继续查询
---@param uri string
---@param client_id? integer
---@return integer? buf
local function document_buffer(uri, client_id)
  local buf = vim.uri_to_bufnr(uri)
  if not vim.api.nvim_buf_is_loaded(buf) then pcall(vim.fn.bufload, buf) end
  if not vim.api.nvim_buf_is_loaded(buf) then return nil end
  -- 常规 FileType 流程可能已 attach；未 attach 时（文件从未打开过）交给返回该位置的 client
  if client_id and vim.lsp.get_client_by_id(client_id) and not vim.lsp.buf_is_attached(buf, client_id) then
    pcall(vim.lsp.buf_attach_client, buf, client_id)
  end
  return buf
end

---在浮窗内以光标处符号再次查询，结果替换当前浮窗内容；失败或无结果时保留当前预览
---@param method string 位置方法，或 'auto'
function drill(method)
  local active = state
  local peek = UiPeek.current()
  if not active or not active.locations or not active.request then return end
  if not peek or vim.api.nvim_get_current_win() ~= peek.win then return end

  local location = active.locations[active.index]
  local buf = document_buffer(location.uri, active.client_id)
  if not buf then
    vim.notify('vv-symbols: failed to load ' .. vim.uri_to_fname(location.uri), vim.log.levels.WARN)
    return
  end

  local win_cursor = vim.api.nvim_win_get_cursor(peek.win)
  local cursor = { line = win_cursor[1] - 1, byte_col = win_cursor[2] }
  M.open(vim.tbl_extend('force', active.request, {
    method = method,
    buf = buf,
    cursor = cursor,
    client_id = active.client_id,
    -- 真实文档未必显示在任何窗口；等待帧画在快照 buffer 的同一位置
    loading_buf = peek.buf,
  }))
end

---按 peek.size 选择宽高来源；比例基准都是整个 editor 的列数与可用行数
--
-- content：宽度取内容宽度、高度取目标范围 + 10 行（至少半屏），比例只作上限
-- screen：比例即实际宽高，与内容无关
local function geometry(peek)
  local width = { ratio = peek.width_ratio }
  local height = { ratio = peek.height_ratio }
  if peek.size == 'screen' then
    return { width = width, max_width = width, height = height, max_height = height, min_height = 1 }
  end
  return {
    min_width = 60,
    max_width = width,
    height = function(ctx) return ctx.span + 10 end,
    min_height = function(ctx) return math.max(10, math.floor(ctx.screen.available / 2)) end,
    max_height = height,
  }
end

---把动作名键位表翻译为 ui_peek 的 lhs → 回调；false 的项不注册
---@param mapping VVSymbolsPeekKeysConfig|false false 全部禁用
---@return table<string, fun()>
local function keys(mapping)
  local actions = {
    confirm = commit,
    jump = commit,
    next = function() M.select(1) end,
    prev = function() M.select(-1) end,
    -- 浮窗是无 LSP 的快照 buffer，源码 buffer 上的 buffer-local 键位到不了这里
    -- 触发键与各位置方法在浮窗内单独注册，查询落到快照对应的真实文档
    trigger = function() drill(configured.method) end,
  }
  for method in pairs(titles) do
    actions[method] = function() drill(method) end
  end
  local result = {}
  if not mapping then return result end
  for action, callback in pairs(actions) do
    if mapping[action] then result[mapping[action]] = callback end
  end
  return result
end

---底部按键提示：只列出真实注册的键；单结果时 next/prev 无操作，不展示
---confirm 与 jump 合并为一条 Jump 提示；顺序即截断优先级，窄窗口先丢弃末尾的 Close
---@param peek VVSymbolsPeekConfig
---@param total integer 当前结果数
---@return VVKeyHint[]
local function hints(peek, total)
  local mapping = peek.keys or {}
  local result = {}

  -- confirm 与 jump 同为跳转动作，合并为一条提示（↵/gf Jump）
  local jump_keys = {}
  if mapping.confirm then jump_keys[#jump_keys + 1] = mapping.confirm end
  if mapping.jump then jump_keys[#jump_keys + 1] = mapping.jump end
  if #jump_keys > 0 then
    result[#result + 1] = { key = table.concat(jump_keys, '/'), desc = 'Jump' }
  end

  if total > 1 then
    if mapping.next then result[#result + 1] = { key = mapping.next, desc = 'Next' } end
    if mapping.prev then result[#result + 1] = { key = mapping.prev, desc = 'Prev' } end
  end

  -- 关闭键由 ui_peek 注册，以它的实际配置为准
  local close_keys = UiPeek.get_config().close_keys
  if type(close_keys) == 'table' and close_keys[1] then
    result[#result + 1] = { key = close_keys[1], desc = 'Close' }
  end
  return result
end

local function stop_loading()
  if loading then loading:stop() end
  loading = nil
end

local function finish_request(active)
  local finish = active and active.on_finish
  if not finish then return end
  active.on_finish = nil
  finish()
end

---释放查询会话；不操作浮窗，供主动关闭与 UI 关闭回调共同使用
local function release_session()
  if not state and not loading then return end
  local active = state
  state = nil
  -- 先使响应失效，再取消请求，避免取消过程触发的回调访问已释放状态
  revision = revision + 1
  stop_loading()
  if active and active.cancel then pcall(active.cancel) end
  finish_request(active)
end

---把 vv-symbols 的 peek 配置翻译为 ui_peek 的几何与键位策略；同表幂等
local function configure(peek)
  if configured == peek then return end
  configured = peek
  UiPeek.setup(vim.tbl_extend('force', geometry(peek), {
    border = peek.border,
    hl = { line = 'CursorLine', range = 'VVSymbolsPreview' },
    on_close = release_session,
    keys = keys(peek.keys),
  }))
end

local function show(location)
  local info = UiPeek.show({
    uri = location.uri,
    range = location.range,
    encoding = state.encoding,
    title = title(location),
    source_win = state.source_win,
  }, configured and configured.hints and { hints = hints(configured, #state.locations) } or nil)
  if not info then
    state = nil
    vim.notify('vv-symbols: failed to read ' .. vim.uri_to_fname(location.uri), vim.log.levels.WARN)
  end
end

-- 客户端就绪时重新读取语义 token，避免沿用 attach 前的判断
local function ready_plan(opts)
  local method = opts.method or 'implementation'
  if method == 'auto' then
    method = M.resolve_method(opts.buf, opts.cursor)
    if method == 'implementation' then
      if Lsp.can_locate(opts, method) then return method, 'definition' end
      method = 'definition'
    end
  end
  if Lsp.can_locate(opts, method) then return method end
end

-- 快照和浮窗中，接收按键的 buffer 与 LSP 文档不是同一个
local function wait_for_client(opts, query, abort)
  local api = vim.api
  local timeout = opts.timeout_ms or require('vv-symbols.config').normalize().timing.timeout_ms
  local group = api.nvim_create_augroup('VVSymbolsPeekWait', { clear = true })
  local tick = api.nvim_buf_get_changedtick(opts.buf)
  local timer
  local function dispose()
    if not group then return end
    api.nvim_del_augroup_by_id(group)
    group = nil
    if not timer:is_closing() then timer:close() end
  end
  local function stop(timed_out)
    if not group then return end
    dispose()
    abort(timed_out)
  end
  api.nvim_create_autocmd({ 'CursorMoved', 'BufLeave', 'WinLeave' }, {
    group = group, buffer = api.nvim_get_current_buf(), callback = function() stop(false) end,
  })
  api.nvim_create_autocmd({ 'BufUnload', 'TextChanged', 'TextChangedI' }, {
    group = group, buffer = opts.buf, callback = function() stop(false) end,
  })
  api.nvim_create_autocmd('LspAttach', {
    group = group, buffer = opts.buf,
    callback = vim.schedule_wrap(function()
      if not group then return end
      if not api.nvim_buf_is_loaded(opts.buf) or api.nvim_buf_get_changedtick(opts.buf) ~= tick then return stop(false) end
      local method, fallback = ready_plan(opts)
      if not method then return end
      dispose()
      query(method, fallback)
    end),
  })
  timer = vim.defer_fn(function() stop(true) end, timeout)
  return dispose
end

---查询并在浮窗预览光标符号的 LSP 位置
---@param opts {method?:string,buf:integer,cursor:{line:integer,byte_col:integer},client_id?:integer,timeout_ms?:integer,include_declaration?:boolean,peek:VVSymbolsPeekConfig,loading_buf?:integer,on_finish?:fun(),before_jump?:fun():boolean?}
function M.open(opts)
  local method = opts.method or 'implementation'
  if method ~= 'auto' and not titles[method] then
    vim.notify(('vv-symbols: peek does not support %s'):format(method), vim.log.levels.WARN)
    return
  end
  configure(opts.peek)

  local current = vim.api.nvim_get_current_win()
  local info = UiPeek.current()
  -- 从浮窗内再次发起时（焦点在 peek），沿用它挂载的源窗口
  local source_win = info and info.win == current and info.source_win or current
  if state and state.source_win ~= source_win then M.close(false) end
  if state and state.cancel then
    state.cancel()
    state.cancel = nil
  end
  finish_request(state)
  if not state then state = { source_win = source_win } end
  state.on_finish = opts.on_finish
  if not info or info.win ~= current then state.before_jump = opts.before_jump end
  -- 浮窗内再次查询：失败或无结果时保留当前预览，不关闭浮窗
  local keep = info ~= nil and info.win == current and state.locations ~= nil
  revision = revision + 1
  local token = revision

  stop_loading()
  local target = Loading.cursor_target(opts.loading_buf or opts.buf, function() return opts.cursor end)
  local handle = target and Loading.start(target)
  loading = handle

  local function query(query_method, fallback_method)
    -- locations 也可能同步回调；不能用已完成请求的 cancel 覆盖后备请求
    local pending = true
    local cancel = Lsp.locations({
      method = query_method,
      buf = opts.buf,
      cursor = opts.cursor,
      client_id = opts.client_id,
      timeout_ms = opts.timeout_ms,
      include_declaration = opts.include_declaration,
    }, function(err, result)
      pending = false
      if revision ~= token then return end
      state.cancel = nil

      local locations = result and result.locations or {}
      -- gopls 对普通函数、变量和包名会返回查询错误，而非空实现列表
      -- 只有调用方提供后备方法（auto）时回退；显式查询仍报告错误
      if fallback_method and (err or #locations == 0) then
        query(fallback_method)
        return
      end

      -- 整条查询链终结时才停止等待帧；过期回调不能影响新请求
      if handle then handle:stop() end
      finish_request(state)
      if revision ~= token then return end
      if err then
        if not keep then M.close(true) end
        local message = type(err) == 'table' and (err.message or vim.inspect(err)) or tostring(err)
        vim.notify(('vv-symbols: %s'):format(message), vim.log.levels.WARN)
        return
      end

      if #locations == 0 then
        if not keep then M.close(true) end
        local label = query_method:gsub('(%a)(%u)', '%1 %2'):lower()
        vim.notify(('No %s found'):format(label), vim.log.levels.INFO)
        return
      end

      -- 结果落地后才切换会话内容：等待期间标题与 ]p / [p 仍对应旧结果
      state.method = query_method
      state.locations = locations
      state.index = 1
      state.encoding = result.encoding
      state.client_id = result.client_id
      state.request = {
        timeout_ms = opts.timeout_ms,
        include_declaration = opts.include_declaration,
        peek = opts.peek,
      }
      show(locations[1])
    end)
    if pending and revision == token then state.cancel = cancel end
  end

  local primary, fallback = ready_plan(opts)
  if primary then
    query(primary, fallback)
  else
    state.cancel = wait_for_client(opts, query, function(timed_out)
      state.cancel = nil
      stop_loading()
      finish_request(state)
      if revision ~= token then return end
      if not keep then M.close(false) end
      if timed_out then vim.notify('vv-symbols: timed out waiting for LSP support for ' .. method, vim.log.levels.WARN) end
    end)
  end
  return function()
    if revision == token then M.close(false) end
  end
end

---把 'auto' 解析为具体方法：光标处语义 token 是类型时查 definition，否则 implementation
---
---类型名上 implementation 只返回实现它的 class 或对象字面量，看不到成员声明；
---不用 type_definition：它会把别名解析到底层类型，交叉/联合等匿名类型返回空
---服务端无语义 token 或 token 未就绪时保持 implementation
---@param buf integer
---@param cursor {line:integer,byte_col:integer} 零基行与字节列
---@return string
function M.resolve_method(buf, cursor)
  for _, token in ipairs(vim.lsp.semantic_tokens.get_at_pos(buf, cursor.line, cursor.byte_col) or {}) do
    if TYPE_TOKENS[token.type] then return 'definition' end
  end
  return 'implementation'
end

---切换预览结果；单结果时无操作，多结果环形切换
---@param delta integer 1 下一个，-1 上一个
function M.select(delta)
  local total = state and state.locations and #state.locations or 0
  if total < 2 or not state.index then return end
  state.index = ((state.index - 1 + delta) % total) + 1
  show(state.locations[state.index])
end

---关闭浮窗、取消进行中的请求；focus_source 默认回源窗口
---@param focus_source? boolean
function M.close(focus_source)
  release_session()
  UiPeek.close(focus_source)
end

---浮窗是否仍打开
---@return boolean
function M.is_open()
  return state ~= nil and UiPeek.is_open()
end

return M
