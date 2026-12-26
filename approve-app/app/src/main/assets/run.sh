# 承認ボタンが Termux で実行するときの前準備。この後ろにコマンドがつながる。
# 引数: $1 = 質問への答え（y / n / 空）、$2 = pw なら標準入力の1行目が sudo のパスワード
__yn=$1
__pw=
# パスワードは変数に持つだけ（export しない・ファイルや引数に出さない）
if [[ $2 == pw ]]; then IFS= read -r __pw; fi
exec </dev/null
__word='(^|[^[:alnum:]_-])sudo([^[:alnum:]_-]|$)'

sudo() {
    echo "Termux 側の sudo は対象外です。ssh srv 'sudo …' の形にしてください" >&2
    return 78
}

# sudo を含むか、答えを決めたときだけ、サーバー側に前処理を足す
ssh() {
    local -
    set +xv
    if [[ $1 == -* || $# -lt 2 ]]; then
        if [[ -n $__pw && "$*" =~ $__word ]]; then
            echo "sudo は ssh ホスト名 'コマンド' の形にしてください（オプションは付けない）" >&2
            return 78
        fi
        command ssh "$@"
        return
    fi
    local host=$1
    shift
    local remote="$*" head= use=
    if [[ -n $__pw && $remote =~ $__word ]]; then
        if [[ -p /dev/stdin && $(readlink /proc/self/fd/0) != "$__stdin" ]]; then
            echo "ssh へのパイプと sudo は同時に使えません" >&2
            return 78
        fi
        use=1
        # 先に認証だけする（違えばすぐ終了）。残った入力は捨て、コマンドには渡さない
        head=$'sudo -k\nsudo -S -p "" -v || exit 77\ncat >/dev/null\n'
    fi
    [[ -n $__yn ]] && head+="exec < <(yes $__yn 2>/dev/null)"$'\n'
    if [[ -z $head ]]; then
        command ssh "$host" "$remote"
        return
    fi
    # 最後に1行置くのは、sudo の親を同じシェルにして認証を引き継ぐため
    local script=$head$remote$'\n__r=$?; sleep 1; exit $__r'
    if [[ $use ]]; then
        printf '%s\n' "$__pw" | command ssh "$host" "bash -c $(printf %q "$script")"
    else
        command ssh "$host" "bash -c $(printf %q "$script")" </dev/null
    fi
}

if [[ -n $__yn ]]; then exec < <(yes "$__yn" 2>/dev/null); fi
# ユーザーが ssh にパイプしたかを見分けるために控える
__stdin=$(readlink /proc/self/fd/0)
