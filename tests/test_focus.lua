local T, child = dofile('tests/helpers.lua').new_set()

local function setup()
  child.lua([[
    vim.o.columns, vim.o.lines = 180, 44
    api = vim.api
    plugin = require('vv-symbols')
    plugin.setup({ lens = { enabled = false } })
    local root = vim.env.VV_TEST_TMP
    vim.fn.writefile({ 'source', 'unchanged' }, root .. '/source.lua')
    vim.fn.writefile({ 'foo()', 'bar()' }, root .. '/target.lua')
    vim.cmd.edit(root .. '/source.lua')
    original = api.nvim_get_current_tabpage()
    left, source = api.nvim_get_current_win(), api.nvim_get_current_buf()
    vim.cmd('belowright vsplit')
    right = api.nvim_get_current_win()
    api.nvim_win_set_cursor(right, { 2, 2 })
    vim.fn.setqflist({
      { filename = root .. '/target.lua', lnum = 1, col = 2, text = 'foo' },
      { filename = root .. '/target.lua', lnum = 2, col = 1, text = 'bar' },
    })
    function open()
      plugin.quickfix()
      panel = api.nvim_get_current_win()
      assert(vim.bo.filetype == 'vv-symbols' and #api.nvim_list_tabpages() == 2)
      assert(api.nvim_get_current_tabpage() ~= original and vim.fn.win_id2win(left) == 0)
    end
    function key(keys) api.nvim_feedkeys(vim.keycode(keys), 'xt', false) end
  ]])
end

for _, action in ipairs({ '<CR>', 'gf' }) do
  T[action .. ' 确认后仅更新原始右分屏并保留跳转记录'] = function()
    setup()
    child.lua([[
      local action = ...
      local destinations = {}
      api.nvim_create_autocmd('User', {
        pattern = 'VVSymbolsJump',
        callback = function(event) destinations[#destinations + 1] = event.data.win end,
      })
      open()
      key(action)
      if action == '<CR>' then
        assert(plugin.is_open() and vim.fn.expand('%:t') == 'target.lua', '确认后仍应在聚焦页')
        api.nvim_set_current_win(panel)
        key('j')
        vim.wait(180)
        key('q')
      end
      assert(not plugin.is_open() and #api.nvim_list_tabpages() == 1)
      assert(api.nvim_get_current_win() == right and api.nvim_win_get_buf(left) == source)
      assert(vim.fn.expand('%:t') == 'target.lua' and vim.deep_equal(api.nvim_win_get_cursor(right), { 1, 1 }))
      assert(vim.deep_equal(destinations, { right }), '只有原窗应收到一次确认事件')
      key('<C-o>')
      assert(api.nvim_get_current_buf() == source, '原窗应可跳回源文件')
    ]], { action })
  end
end

T['用户添加分屏后不删除工作区，也不抢走其他标签页的焦点'] = function()
  setup()
  child.lua([[
    open()
    vim.cmd('wincmd l')
    vim.cmd('vsplit')
    local added = api.nvim_get_current_win()
    vim.cmd('tabnew')
    local later = api.nvim_get_current_win()
    plugin.close()
    assert(api.nvim_get_current_win() == later and api.nvim_win_is_valid(added))
    assert(api.nvim_win_get_buf(right) == source)
  ]])
end

T['直接关闭侧栏窗口或临时页都可重新打开'] = function()
  setup()
  child.lua([[
    for _, cmd in ipairs({ 'close', 'tabclose' }) do
      open()
      vim.cmd(cmd)
      assert(vim.wait(500, function() return #api.nvim_list_tabpages() == 1 and not plugin.is_open() end))
      assert(api.nvim_get_current_win() == right and api.nvim_win_get_buf(right) == source)
    end
  ]])
end

return T
