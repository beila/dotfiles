local config_dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
vim.cmd.packadd('nvim-lspconfig')
vim.cmd.filetype('on')
dofile(config_dir .. '/vimrcs/my-haskell.lua')

local base = vim.fn.tempname()
local source = base .. '/standalone'
vim.fn.mkdir(source, 'p')
vim.fn.writefile({ 'module Local where', 'value :: Int', 'value = 1' }, source .. '/Local.hs')
vim.fn.writefile({ 'module Main where', 'import Local', 'main = print value' }, source .. '/Main.hs')

local project = base .. '/project'
vim.fn.mkdir(project .. '/src', 'p')
vim.fn.writefile({}, project .. '/example.cabal')
local nested = vim.fn.bufadd(project .. '/src/Example.hs')
local detected
vim.lsp.config.hls.root_dir(nested, function(root) detected = root end)
assert(detected == project, 'expected the Cabal project root, got ' .. tostring(detected))

vim.cmd.edit(vim.fn.fnameescape(source .. '/Main.hs'))
local buf = vim.api.nvim_get_current_buf()
local client
assert(vim.wait(15000, function()
    client = vim.lsp.get_clients({ bufnr = buf, name = 'hls' })[1]
    return client and client.initialized
end), 'HLS did not attach to Main.hs')

local reply = assert(client:request_sync('textDocument/inlayHint', {
    textDocument = { uri = vim.uri_from_bufnr(buf) },
    range = { start = { line = 0, character = 0 }, ['end'] = { line = 2, character = 0 } },
}, 15000, buf))
assert(not reply.err, vim.inspect(reply.err))
assert(vim.iter(reply.result):any(function(hint)
    return hint.position.line == 1 and hint.label:match('value')
end), 'expected an import hint for Local.value')
assert(client.root_dir == source, 'expected the standalone source directory as the HLS root')

client:stop()
vim.fn.delete(base, 'rf')
print('PASS: HLS resolves sibling imports and preserves Cabal project roots')
