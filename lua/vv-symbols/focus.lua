-- 聚焦页只借用源码 buffer，不拆除或重建原来的分屏
local api = vim.api
local M = {}

local function editor(win)
  local cfg = api.nvim_win_get_config(win)
  return cfg.relative == '' and not cfg.external and not vim.wo[win].winfixbuf and not vim.wo[win].diff
    and vim.bo[api.nvim_win_get_buf(win)].buftype == ''
end

---@class VVSymbolsFocus
---@field origin integer
---@field buf integer 原窗最后一次由本会话确认的文件
---@field tab integer
---@field win integer

---@param origin integer?
---@return VVSymbolsFocus?
function M.open(origin)
  if not origin or origin ~= api.nvim_get_current_win() or not editor(origin) then return end
  for _, other in ipairs(api.nvim_tabpage_list_wins(0)) do
    if other ~= origin and editor(other) then
      local buf = api.nvim_win_get_buf(origin)
      vim.cmd('tab split')
      return { origin = origin, buf = buf, tab = api.nvim_get_current_tabpage(), win = api.nvim_get_current_win() }
    end
  end
end

---确认时直接在原窗建立跳转记录和固定标签，临时页只同步显示落点
---@param focus VVSymbolsFocus?
function M.commit(focus, preview, node)
  if not focus or preview.source_win ~= focus.win or not api.nvim_win_is_valid(focus.origin)
    or api.nvim_win_get_buf(focus.origin) ~= focus.buf or not editor(focus.origin) then
    return preview:commit(node)
  end
  if not preview:commit(node, focus.origin) then return false end

  focus.buf = api.nvim_win_get_buf(focus.origin)
  api.nvim_win_set_buf(focus.win, focus.buf)
  api.nvim_win_set_cursor(focus.win, api.nvim_win_get_cursor(focus.origin))
  vim.cmd('normal! zvzz')

  return true
end

---@param focus VVSymbolsFocus
function M.close(focus)
  if not api.nvim_tabpage_is_valid(focus.tab) or not api.nvim_win_is_valid(focus.origin) then return end
  if not api.nvim_win_is_valid(focus.win) or api.nvim_win_get_tabpage(focus.win) ~= focus.tab then return end
  -- 用户新增分屏或换了文件时，临时页已成为普通工作区，不能连带关闭
  if api.nvim_win_get_buf(focus.win) ~= focus.buf or api.nvim_win_get_buf(focus.origin) ~= focus.buf then return end

  for _, win in ipairs(api.nvim_tabpage_list_wins(focus.tab)) do
    if win ~= focus.win and api.nvim_win_get_config(win).relative == '' then
      local buf = api.nvim_win_get_buf(win)
      if not (vim.wo[win].winfixwidth and vim.wo[win].winfixbuf and vim.bo[buf].buftype == 'nofile'
        and vim.bo[buf].bufhidden == 'wipe') then return end
    end
  end

  if api.nvim_get_current_tabpage() == focus.tab then api.nvim_set_current_win(focus.origin) end
  if api.nvim_tabpage_is_valid(focus.tab) then
    vim.cmd('tabclose ' .. api.nvim_tabpage_get_number(focus.tab))
  end
end

return M
