local H = dofile('tests/helpers.lua')
local T, child = H.new_set()

T['单位置跳转、编码与取消隔离'] = function()
  child.lua_func(function()
    -- 公共 API 回归：去重后的单目标直接跳转，不打开加载分屏
    local requests = {}
    package.loaded['vv-symbols.lsp'] = {
      symbols = function() error('位置查询不得请求文档符号') end,
      locations = function(opts, callback)
        requests[#requests + 1] = { opts = opts, callback = callback }
        return function() end
      end,
    }
    local plugin = require('vv-symbols')
    plugin.setup({ lens = { enabled = false } })
    local source, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
    vim.api.nvim_buf_set_name(source, (vim.env.VV_TEST_TMP .. '/vv-single-source.ts'))
    vim.api.nvim_buf_set_lines(source, 0, -1, false, { 'target()' })
    local target = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(target, (vim.env.VV_TEST_TMP .. '/vv-single-target.ts'))
    vim.api.nvim_buf_set_lines(target, 0, -1, false, { '/* 中文 */ target()' })
    local location = {
      uri = vim.uri_from_bufnr(target),
      range = { start = { line = 0, character = 9 }, ['end'] = { line = 0, character = 15 } },
    }
    for _, method in ipairs({ 'definition', 'references', 'implementation', 'declaration', 'type_definition' }) do
      vim.api.nvim_win_set_buf(win, source)
      vim.api.nvim_win_set_cursor(win, { 1, 0 })
      plugin.locations({ method = method })
      assert(not plugin.is_open() and #vim.api.nvim_list_wins() == 1, '查询进行中不得打开加载分屏')
      requests[#requests].callback(nil, { locations = { location, location }, encoding = 'utf-16' })
      assert(not plugin.is_open(), '重复位置应视为一个目标')
      assert(vim.api.nvim_get_current_buf() == target, method .. ' 必须跳转到目标文件')
      assert(vim.api.nvim_win_get_cursor(win)[2] == 13, 'UTF-16 目标列必须换算为字节列')
      local ns = vim.api.nvim_get_namespaces()['vv-symbols.locations']
      assert(#vim.api.nvim_buf_get_extmarks(source, ns, 0, -1, {}) == 0, '直接跳转应释放源码标记')
    end
    vim.api.nvim_win_set_buf(win, source)
    plugin.references()
    local cancelled = requests[#requests]
    plugin.close()
    cancelled.callback(nil, { locations = { location }, encoding = 'utf-16' })
    assert(vim.api.nvim_get_current_buf() == source and not plugin.is_open(), '关闭应取消延迟的单结果跳转')

    -- 两个分屏显示同一 buffer，不能靠文件名推断发起窗口
    vim.o.columns = 180
    vim.cmd('belowright vsplit')
    local origin = vim.api.nvim_get_current_win()
    local original_tab, layout = vim.api.nvim_get_current_tabpage(), vim.fn.winlayout()
    plugin.references()
    requests[#requests].callback(nil, {
      locations = {
        location,
        {
          uri = vim.uri_from_bufnr(source),
          range = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 6 } },
        },
      },
      encoding = 'utf-16',
    })
    assert(plugin.is_open(), '多目标应打开结果列表')
    assert(vim.api.nvim_get_current_tabpage() ~= original_tab, '多分屏的引用列表默认在临时页打开')
    vim.api.nvim_feedkeys('q', 'xt', false)
    assert(not plugin.is_open(), 'q 应关闭引用面板')
    assert(#vim.api.nvim_list_tabpages() == 1 and vim.deep_equal(vim.fn.winlayout(), layout), '应保留原窗口布局')
    assert(vim.api.nvim_get_current_win() == origin, 'q 应回到发起引用查询的右侧分屏')
    vim.api.nvim_win_close(origin, true)
    vim.api.nvim_set_current_win(win)
    plugin.references()
    requests[#requests].callback(nil, { locations = {}, encoding = 'utf-16' })
    assert(not plugin.is_open(), '空结果不得创建侧栏')
    plugin.close()
    plugin.disable()
    -- 空的成功响应对所有 LSP location 查询同样保持静默
    local notify = vim.notify
    local notifications = 0
    vim.notify = function() notifications = notifications + 1 end
    plugin.setup({ lens = { enabled = false } })
    for _, method in ipairs({ 'references', 'implementation', 'definition', 'declaration', 'type_definition' }) do
      plugin.locations({ buf = source, method = method, cursor = { line = 0, byte_col = 0 } })
      requests[#requests].callback(nil, { locations = {}, encoding = 'utf-16' })
      assert(not plugin.is_open(), method .. ' 的空结果不得打开侧栏')
    end
    vim.notify = notify
    assert(notifications == 0, 'LSP 空结果不得发出通知')
    plugin.disable()
  end)
end

return T
