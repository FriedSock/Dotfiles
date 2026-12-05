-- Resize images that Claude Code pins into its Neovim :terminal conversation
-- (placed by the nvim-image skill, which keeps them in _G.claude_images).
--
--   ,=  make the current image larger
--   ,-  make the current image smaller
--   ,o  open the current image in a modal (bigger, animated, CRT shader off)
--
-- The "current" image is the one whose anchor line is nearest the cursor,
-- falling back to the newest image when none are in this buffer.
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

function M.setup()
  vim.keymap.set("n", "<leader>=", function() M.resize(STEP) end, { desc = "Claude image: larger" })
  vim.keymap.set("n", "<leader>-", function() M.resize(-STEP) end, { desc = "Claude image: smaller" })
  vim.keymap.set("n", "<leader>o", M.open, { desc = "Claude image: open in modal" })
end

return M
