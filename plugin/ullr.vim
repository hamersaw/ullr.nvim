if exists('g:loaded_ullr') | finish | endif
let g:loaded_ullr = 1

if !has('nvim-0.10')
  echohl WarningMsg | echom 'ullr.nvim requires Neovim 0.10+' | echohl None
  finish
endif

" Ensure setup() runs even without explicit user config.
" Users who want custom config should call require('ullr').setup{...} themselves,
" which will override this default invocation.
lua if not _G.__ullr_setup_done then _G.__ullr_setup_done = true; require('ullr').setup() end
