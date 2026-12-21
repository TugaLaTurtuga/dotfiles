set -g fish_greeting

alias rnix="sudo nixos-rebuild switch"
alias cnix="cd /etc/nixos/; clear; sudo nvim"
alias nconf="cd ~/.config/nvim; clear; nvim"
alias fconf="cd ~/.config/fish; clear; nvim"
alias hconf="cd ~/.config/hypr; clear; nvim"
alias kconf="cd ~/.config/kitty; clear; nvim"
alias wconf="cd ~/.config/wallust; clear; nvim"

alias n="nvim"
alias g="git"

alias ghd="gh-dash"
alias lg="lazygit"
alias gtd="tea-dash"
alias docs="man"
function wallpaper
    awww img --transition-type wipe --transition-angle 30 --transition-step 10 --transition-duration 0.5 $argv[1]
    wallust run -q $argv[1]
end

alias mail="meli"
alias wifi="impala"
alias bluetooth="bluetui"
alias browser="firefox & diswon"
alias f="nnn -e -H"
alias passtui="passepartui"

oh-my-posh init fish --config darkblood | source
fastfetch

