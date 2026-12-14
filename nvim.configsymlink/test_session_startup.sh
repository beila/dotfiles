#!/usr/bin/env bash
set -euo pipefail

config_dir=$(cd -- "$(dirname -- "$0")" && pwd)
test_home=$(mktemp -d)
trap 'rm -rf -- "$test_home"' EXIT
cd -- "$test_home"
export XDG_CONFIG_HOME="$test_home/config" XDG_DATA_HOME="$test_home/data"
export XDG_STATE_HOME="$test_home/state" XDG_CACHE_HOME="$test_home/cache"
fixture="$XDG_CONFIG_HOME/nvim"
mkdir -p "$fixture/lua" "$fixture/colors"
ln -s "$config_dir/myvimrc" "$fixture/init.vim"
ln -s "$config_dir/lua/session-focus.lua" "$fixture/lua/session-focus.lua"
touch "$fixture/colors/github_dark_high_contrast.vim" first second third 'other file' another

terminal_nvim() {
    local command
    : >layout
    printf -v command '%q ' nvim --noplugin -i NONE -n "$@"
    env HOME="$test_home" SHELL=bash TERM=xterm-256color \
        timeout 10s script -qefc "$command" /dev/null </dev/null >terminal.log
}

gui_nvim() {
    : >layout
    env HOME="$test_home" NVIM_TEST_FILE="${1-}" timeout 10s \
        nvim --headless -u NONE -i NONE -n -c 'source /dev/stdin' <<'VIM'
let args = ['nvim', '--embed', '--noplugin', '-i', 'NONE', '-n', '+source layout.vim', '+qa!']
if !empty($NVIM_TEST_FILE)
    call add(args, $NVIM_TEST_FILE)
endif
let child = jobstart(args, {'rpc': v:true})
call rpcrequest(child, 'nvim_set_client_info', 'neovide', {}, 'ui', {}, {})
call rpcrequest(child, 'nvim_ui_attach', 80, 24, {'rgb': v:true})
if jobwait([child], 5000) != [0] | cquit! | endif
qa!
VIM
}

cat > layout.vim <<'VIM'
let layout = []
for tab in range(1, tabpagenr('$'))
    let names = map(tabpagebuflist(tab), {_, buf -> fnamemodify(bufname(buf), ':t')})
    call add(layout, join(names, '|'))
endfor
call writefile(layout, 'layout')
VIM

terminal_nvim '+edit first' '+vsplit second' '+tabnew third' '+argadd first' '+qa!'
terminal_nvim '+source layout.vim' '+qa!'
diff -u <(printf '%s\n' 'second|first' third) layout
gui_nvim
diff -u <(printf '%s\n' 'second|first' third) layout

cp .session.vim saved-session
cp .session-focus.json saved-focus
check_saved() {
    cmp saved-session .session.vim
    cmp saved-focus .session-focus.json
}

terminal_nvim '+source layout.vim' '+argdelete *' '+qa!' -- 'other file'
diff -u <(printf '%s\n' 'other file') layout
check_saved

terminal_nvim -p '+source layout.vim' '+qa!' 'other file' another
diff -u <(printf '%s\n' 'other file' another) layout
check_saved

gui_nvim 'other file'
diff -u <(printf '%s\n' 'other file') layout
check_saved

env HOME="$test_home" SHELL=bash TERM=xterm-256color timeout 10s script -qefc \
    'printf "piped text\n" | nvim --noplugin -i NONE -n "+source layout.vim" "+write! input.txt" "+qa!" -' \
    /dev/null </dev/null >terminal.log
diff -u <(printf '\n') layout
diff -u <(printf '%s\n' 'piped text') input.txt
check_saved

env HOME="$test_home" nvim --headless --noplugin -i NONE -n '+source layout.vim' '+qa!'
diff -u <(printf '\n') layout
check_saved
echo 'PASS: terminal and embedded GUI sessions, file arguments, piped input, and headless startup'
