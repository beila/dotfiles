-- Haskell: LSP, linter, formatter
-- Tools installed via nix in nvim.nix:
--   haskell-language-server, fourmolu, hlint
-- DAP: haskell-debug-adapter — not in nixpkgs, broken in mason

-- LSP: hls (uses fourmolu for formatting, hlint for hints)
local hls = vim.lsp.config.hls
if not hls then return end

vim.lsp.config.hls = {
    filetypes = { 'haskell', 'lhaskell', 'cabal' },
    root_dir = function(bufnr, on_dir)
        hls.root_dir(bufnr, function(root)
            local file = vim.api.nvim_buf_get_name(bufnr)
            if not root and vim.fn.isabsolutepath(file) == 1 then
                -- HLS needs the source directory to resolve sibling imports in standalone files.
                root = vim.fs.dirname(file)
            end
            on_dir(root)
        end)
    end,
    settings = {
        haskell = {
            formattingProvider = 'fourmolu',
        },
    },
}
vim.lsp.enable('hls')
