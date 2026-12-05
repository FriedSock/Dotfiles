-- Claude Code in a Neovim :terminal. Terminal buffers running `claude` get
-- filetype=claude, and these normal-mode mappings exist only in them:
--
--   ,=      make the current image larger
--   ,-      make the current image smaller
--   ,o      open the current image in a modal (bigger, animated, CRT shader off)
--   Ctrl-o  send Ctrl-o to Claude Code (expand / collapse) instead of the jumplist
--
-- Images are placed by the nvim-image skill, which keeps them in
-- _G.claude_images. The "current" image is the one whose anchor line is nearest
-- the cursor, falling back to the newest image when none are in this buffer.
local M = {}

local STEP = 3 -- rows per key press
local MIN_HEIGHT = 2

local function images()
  local live = {}
  for _, p in ipairs(_G.claude_images or {}) do
    if not p.closed then
      table.insert(live, p)
    end
  end
  _G.claude_images = live
  return live
end

-- 1-based row of the line the image hangs below, read from its extmark so it
-- follows the text as the buffer changes.
local function anchor_row(p)
  for _, id in ipairs(p.eids or {}) do
    local m = vim.api.nvim_buf_get_extmark_by_id(p.buf, p.ns, id, {})
    if m[1] then
      return m[1] + 1
    end
  end
end

function M.current()
  local list = images()
  local buf, cur = vim.api.nvim_get_current_buf(), vim.fn.line(".")
  local best, best_d
  for _, p in ipairs(list) do
    local row = p.buf == buf and anchor_row(p)
    if row then
      local d = math.abs(cur - row)
      if not best_d or d < best_d then
        best, best_d = p, d
      end
    end
  end
  return best or list[#list]
end

local function flash(p)
  local row = anchor_row(p)
  if not row then
    return
  end
  local ns = vim.api.nvim_create_namespace("claude_images_flash")
  vim.hl.range(p.buf, ns, "Search", { row - 1, 0 }, { row - 1, -1 })
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(p.buf) then
      vim.api.nvim_buf_clear_namespace(p.buf, ns, 0, -1)
    end
  end, 300)
end

function M.resize(rows)
  local p = M.current()
  if not p then
    vim.notify("No Claude images on screen", vim.log.levels.INFO)
    return
  end
  local win = vim.fn.win_findbuf(p.buf)[1]
  local win_width = win and vim.api.nvim_win_get_width(win) or vim.o.columns
  local h = p.opts.max_height or 18
  local w = p.opts.max_width or 80
  local new_h = math.max(MIN_HEIGHT, h + rows)
  local new_w = math.min(win_width - 4, math.max(4, math.floor(w * new_h / h + 0.5)))
  p.opts.max_height, p.opts.max_width = new_h, new_w
  p._state = nil -- snacks skips re-rendering when its state is unchanged
  p:update()
  flash(p)
end

local SHOW = vim.fn.expand("~/.claude/skills/nvim-image/scripts/show-image.sh")

function M.open()
  local p = M.current()
  if not p then
    vim.notify("No Claude images on screen", vim.log.levels.INFO)
    return
  end
  -- claude_src: the original media (e.g. a frames folder for an animation),
  -- set by the skill; otherwise the file snacks is showing.
  local src = p.claude_src or p.img.src
  flash(p)
  vim.system({ SHOW, src, "--modal" }, { env = { NVIM = vim.v.servername }, text = true }, function(r)
    if r.code ~= 0 then
      vim.schedule(function()
        vim.notify("Claude image modal: " .. vim.trim((r.stderr or "") .. (r.stdout or "")), vim.log.levels.ERROR)
      end)
    end
  end)
end

-- Send Ctrl-o (expand / collapse) to Claude Code. Collapsing makes it reprint
-- the conversation; with the scrollback full, old lines drop off the top and
-- Neovim keeps the normal-mode cursor on the text it was on, which drags the
-- view up the conversation. If the view was at the bottom, follow the output
-- back down, as terminal mode would.
function M.toggle_expand()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local follow = vim.fn.line("w$") >= vim.fn.line("$") - 1
  vim.fn.chansend(vim.b.terminal_job_id, "\x0f")
  if not follow then
    return
  end
  for _, ms in ipairs({ 100, 300, 700, 1500 }) do -- the reprint streams in over ~1s
    vim.defer_fn(function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf and vim.fn.mode() == "n" then
        vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
      end
    end, ms)
  end
end

-- Is `claude` running under this terminal's shell? Looks a few levels down,
-- in case it was started through a wrapper.
local function runs_claude(pid, depth)
  depth = depth or 0
  for _, child in ipairs(vim.api.nvim_get_proc_children(pid)) do
    local proc = vim.api.nvim_get_proc(child)
    if proc and proc.name == "claude" then
      return true
    end
    if depth < 2 and runs_claude(child, depth + 1) then
      return true
    end
  end
  return false
end

local MAPS = {
  { "<leader>=", function() M.resize(STEP) end, "Claude image: larger" },
  { "<leader>-", function() M.resize(-STEP) end, "Claude image: smaller" },
  { "<leader>o", function() M.open() end, "Claude image: open in modal" },
  { "<C-o>", function() M.toggle_expand() end, "Claude Code: expand / collapse" },
}

local function map(buf)
  for _, m in ipairs(MAPS) do
    vim.keymap.set("n", m[1], m[2], { buffer = buf, desc = m[3] })
  end
end

local function unmap(buf)
  for _, m in ipairs(MAPS) do
    pcall(vim.keymap.del, "n", m[1], { buffer = buf })
  end
end

-- Give a terminal buffer filetype=claude while Claude Code runs in it, and take
-- it away (with the mappings) once Claude Code exits but the shell stays.
function M.detect(buf)
  if vim.bo[buf].buftype ~= "terminal" then
    return
  end
  local pid = vim.b[buf].terminal_job_pid
  local claude = pid and runs_claude(pid) or false
  if claude and vim.bo[buf].filetype ~= "claude" then
    vim.bo[buf].filetype = "claude"
  elseif not claude and vim.bo[buf].filetype == "claude" then
    vim.bo[buf].filetype = ""
    unmap(buf)
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("claude_buffers", { clear = true })
  -- BufEnter: switching to the buffer. TermLeave: leaving terminal mode, e.g.
  -- just after starting or quitting claude in it.
  vim.api.nvim_create_autocmd({ "BufEnter", "TermLeave" }, {
    group = group,
    callback = function(args) M.detect(args.buf) end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "claude",
    callback = function(args) map(args.buf) end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    M.detect(buf)
    if vim.bo[buf].filetype == "claude" then
      map(buf) -- already claude (setup run again): FileType won't fire
    end
  end
end

return M
