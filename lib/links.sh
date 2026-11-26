# shellcheck shell=bash
# Config linking. Everything under modules/<m>/home/ mirrors $HOME.
# Linking granularity: the first path component that is NOT a "container".
#   home/.zshrc                  -> ~/.zshrc
#   home/.config/nvim/           -> ~/.config/nvim         (whole directory)
#   home/.local/bin/foo          -> ~/.local/bin/foo
#   home/.local/scripts/         -> ~/.local/scripts       (whole directory)
#   home/.hermes/config.yaml     -> ~/.hermes/config.yaml  (~/.hermes also holds live DBs and secrets)
LINK_CONTAINERS=(.config .local .local/share .local/bin .hermes)

# links_of <module>  -> lines "src<TAB>dst"
links_of() {
  local home="$DOT_ROOT/modules/$1/home"
  [[ -d $home ]] || return 0
  _links_walk "$home" ""
}

_links_walk() {
  local home=$1 rel=$2 e r
  local -a entries
  local restore; restore=$(shopt -p nullglob dotglob)
  shopt -s nullglob dotglob
  entries=("$home/${rel:+$rel/}"*)
  eval "$restore"
  for e in "${entries[@]}"; do
    r=${rel:+$rel/}${e##*/}
    [[ ${e##*/} == .gitkeep ]] && continue
    if [[ -d $e && ! -L $e ]] && in_list "$r" "${LINK_CONTAINERS[@]}"; then
      _links_walk "$home" "$r"
    else
      printf '%s\t%s\n' "$e" "$HOME/$r"
    fi
  done
}

# config_src <module> <dst> -> the repo file/dir that module installs at dst
config_src() {
  local src d
  while IFS=$'\t' read -r src d; do [[ $d == "$2" ]] && { printf '%s' "$src"; return 0; }; done < <(links_of "$1")
  return 1
}

# link_unit <path relative to $HOME> -> the part that would be linked
link_unit() {
  local rel=$1 acc='' part
  local IFS=/
  for part in $rel; do
    acc=${acc:+$acc/}$part
    in_list "$acc" "${LINK_CONTAINERS[@]}" || { printf '%s\n' "$acc"; return; }
  done
  printf '%s\n' "$acc"
}

# link_state <src> <dst> -> ok | missing | conflict | same | foreign
#   same    = a real file/dir with identical content (an old copy)
#   foreign = a symlink pointing somewhere else
link_state() {
  local src=$1 dst=$2
  if [[ -L $dst ]]; then
    [[ $(readlink "$dst") == "$src" ]] && echo ok || echo foreign
  elif [[ -e $dst ]]; then
    if diff -rq "$src" "$dst" >/dev/null 2>&1; then echo same; else echo conflict; fi
  else
    echo missing
  fi
}

_backup() {
  local dst=$1 rel=${1#"$HOME"/}
  run mkdir -p "$(dirname "$BACKUP_DIR/$rel")" && run mv "$dst" "$BACKUP_DIR/$rel"
}

link_apply() {
  local src=$1 dst=$2 st
  st=$(link_state "$src" "$dst")
  case $st in
    ok) return 0 ;;
    conflict | same | foreign) _backup "$dst" || return 1 ;;
  esac
  run mkdir -p "$(dirname "$dst")" && run ln -s "$src" "$dst"
}

link_remove() {
  local src=$1 dst=$2
  if [[ -L $dst && $(readlink "$dst") == "$src" ]]; then run rm "$dst"; fi
}

# tree_hash <path>: content hash of a file or a whole directory tree
tree_hash() {
  if [[ -d $1 ]]; then
    (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha1sum) | sha1sum | cut -c1-40
  else
    sha1sum <"$1" | cut -c1-40
  fi
}

# copy_apply <src> <dst>: install a real copy instead of a symlink.
# Identical copies are left alone; anything else at dst is backed up first.
copy_apply() {
  local src=$1 dst=$2 st
  st=$(link_state "$src" "$dst")
  case $st in
    same) return 0 ;;
    conflict | ok | foreign) _backup "$dst" || return 1 ;;
  esac
  run mkdir -p "$(dirname "$dst")" && run cp -a "$src" "$dst"
}

# config_label <mode> <state>: short human description for pickers / plans
config_label() {
  case $1:$2 in
    *:missing) echo "new" ;;
    link:ok) echo "linked" ;;
    copy:same) echo "up to date" ;;
    link:same) echo "identical copy → link" ;;
    copy:ok) echo "symlink → replace with copy" ;;
    *:conflict) echo "differs → backup + replace" ;;
    *:foreign) echo "other symlink → backup + replace" ;;
  esac
}

# ---------------------------------------------------------------- config mode
# How module configs are put in place on this machine: link (default) or copy.
# Chosen in `dot setup`, stored in $DOT_CONFIG_DIR/config-mode.
CONFIG_MODE_FILE="$DOT_CONFIG_DIR/config-mode"

config_mode() {
  local m=''
  [[ -f $CONFIG_MODE_FILE ]] && read -r m <"$CONFIG_MODE_FILE"
  [[ $m == copy ]] && echo copy || echo link
}

config_mode_set() {
  [[ $1 == link || $1 == copy ]] || return 1
  [[ $DOT_DRY == 1 ]] && return 0
  mkdir -p "$DOT_CONFIG_DIR"
  echo "$1" >"$CONFIG_MODE_FILE"
}

# config_in_place <state>: nothing to do for this link_state in the current mode
config_in_place() {
  case $(config_mode):$1 in link:ok | copy:same) return 0 ;; *) return 1 ;; esac
}

# config_put <module> <src> <dst>: link or copy, per config_mode
config_put() {
  if [[ $(config_mode) == copy ]]; then
    copy_apply "$2" "$3" && copy_rec_add "$1" "$3"
  else
    link_apply "$2" "$3" && copy_rec_del "$3"
  fi
}

# config_take <src> <dst>: remove what dot put there (our link, or a recorded
# copy, which is backed up first); anything else is left alone
config_take() {
  local st; st=$(link_state "$1" "$2")
  if [[ $st == ok ]]; then
    link_remove "$1" "$2"
  elif [[ -e $2 && ! -L $2 ]] && copy_rec_list | cut -f2 | grep -qxF "$2"; then
    _backup "$2" && copy_rec_del "$2"
  else
    return 1
  fi
}
