#!/bin/bash
#
# Сторож палитры Digitable.
#
# Цветов в дереве шесть файлов: схема Vim, тема bat/delta, alacritty, tmux,
# bpytop. Палитра у них одна, и разъехаться ей нельзя. Раньше числа и замеры
# контраста жили в комментарии к схеме — комментарий ничего не сторожит.
# Теперь источник один: theme/digitable.flang, а этот скрипт сверяет с ним
# дерево.
#
# Проверяется три вещи, и первые две делятся по сложности счёта:
#   1. ЗДЕСЬ, всегда и без компилятора: каждый цвет в конфигах либо объявлен
#      в спеке, либо является подмесью «цвет N% поверх фона» — арифметика
#      целочисленная, её незачем никуда уносить. И наоборот: объявленный
#      цвет обязан быть где-то использован.
#   2. В flang, если он установлен: контраст по WCAG (там нужна степень 2.4)
#      и пороги. Компилятор доказывает завершение и гоняет примеры с точными
#      числами. Без flang этот пункт не считается пройденным — он честно
#      печатается как «не мерил», а не как «ок».
#   3. ЗДЕСЬ же: пороги заряда батареи записаны в трёх местах — в спеке, в
#      блоке панели tmux (configs/.config/tmux/battery.sh) и в конфиге
#      приглашения (configs/.p10k.zsh). Ни sh, ни zsh спеку не читают,
#      поэтому числа там продублированы; сверка держит их вместе.
#
# Ключи:
#   (без ключей)  прогнать проверку
#   --selftest    отрицательный контроль: подсунуть конфигу цвет не из палитры
#                 (и порог не из спеки) и убедиться, что проверка ПАДАЕТ

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
SPEC="$REPO_DIR/theme/digitable.flang"
# Компилятор языка спеки. Переопределяется переменной окружения FLANG —
# он ставится не из этого репозитория (brew install digitable-lol/tap/flang).
FLANG="${FLANG:-flang}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; NC='\033[0m'

# Файлы, которые красят. Список явный: добавили новый — впишите сюда,
# иначе его цвета никто не сторожит.
PAINTED="theme/digitable.html
configs/.vim/colors/digitable.vim
configs/.alacritty.toml
configs/.gitconfig
configs/.config/tmux/.tmux.conf
configs/.config/tmux/battery.sh
configs/.config/bat/themes/digitable.tmTheme
configs/.config/bpytop/themes/digitable.theme
configs/.config/lf/colors
configs/.config/lf/lfrc
configs/.config/vifm/colors/digitable.vifm
configs/.zshrc
configs/.p10k.zsh
configs/.logseq/settings/logseq-agenda.json
configs/.logseq/settings/logseq-journals-calendar.json
configs/.logseq/settings/logseq-todo-plugin.json"

# Цвета, которые остаются чужими, и почему это не забывчивость. Палитра
# Digitable тёмная: светлого набора поверхностей в ней нет вовсе. Плагины
# logseq хранят пару «светлый / тёмный» в одном файле, и светлую половину
# подменить нечем — подставить туда наугад значило бы выдумать формат за
# автора. Пары «файл цвет», а не голые цвета: так чужое значение не
# просочится в другой файл молча.
FOREIGN="configs/.logseq/settings/logseq-journals-calendar.json #ffffff
configs/.logseq/settings/logseq-todo-plugin.json #ffffff
configs/.logseq/settings/logseq-todo-plugin.json #f7f7f7"

# Доли подмеси, которыми пользуется палитра: 12% и 30% — панели «получилось» и
# «не получилось», 16% — подсветка совпадения поиска.
RATIOS="0.12 0.16 0.30"

fail=0

# Цвет в дереве записан двумя способами, и оба надо уметь прочитать.
# Первый — привычный #rrggbb. Второй — 24-битный ANSI SGR: 38;2;R;G;B для
# текста и 48;2;R;G;B для фона. Так и только так цвет записывается в цветах
# lf, в его же опциях (promptfmt, cursoractivefmt и прочие) и в EZA_COLORS —
# без второй ветки эти файлы лежали бы в списке несторожёнными, а проверка
# печатала бы про них «ok», ничего не посмотрев.
hexes_of() {
    {
        grep -oiE '#[0-9a-f]{6}' "$1"
        grep -oE '[34]8;2;[0-9]{1,3};[0-9]{1,3};[0-9]{1,3}' "$1" \
            | awk -F';' '$3 < 256 && $4 < 256 && $5 < 256 { printf "#%02x%02x%02x\n", $3, $4, $5 }'
    } | tr 'A-F' 'a-f' | sort -u
}

# Палитра берётся из спеки — из тела функции «Палитра», а не из всего файла.
# В спеке цвет записан числами (кр/зел/син), шестнадцатеричная запись из них
# считается: у цвета одно место правды. Здесь считается то же самое, чтобы
# сверять дерево можно было и без компилятора.
read_palette() {
    [ -f "$SPEC" ] || { echo -e "${RED}нет спеки $SPEC${NC}" >&2; exit 2; }
    local pal
    pal="$(awk '
        # Ёлочки написаны буквами, а не точкой: в локали C awk считает
        # байты, и точка совпала бы с половиной «. Тогда тело функции не
        # находится, палитра выходит пустой, и проверка краснеет на всём
        # дереве разом — ложная тревога вместо проверки.
        /функция «Палитра»/ { on = 1; next }
        on && /запись/ {
            line = $0
            gsub(/"[^"]*"/, "", line)          # имя цвета выкидываем: в нём бывают цифры
            n = 0
            while (match(line, /[0-9]+/)) {
                v[++n] = substr(line, RSTART, RLENGTH)
                line = substr(line, RSTART + RLENGTH)
            }
            if (n >= 3) printf "#%02x%02x%02x\n", v[1], v[2], v[3]
        }
        on && /\]/ { on = 0 }
    ' "$SPEC" | sort -u)"
    if [ -z "$pal" ]; then
        echo -e "${RED}в $SPEC не нашлось тела функции «Палитра» — палитру не с чем сверять${NC}" >&2
        exit 2
    fi
    printf '%s\n' "$pal"
}

# Подмесь: цвет доли a поверх фона. Возвращает 0, если $2 получается из
# какого-нибудь цвета палитры.
is_mix() {
    local target="$1" bg="$2" pal="$3"
    awk -v target="$target" -v bg="$bg" -v ratios="$RATIOS" -v pal="$(printf '%s' "$pal" | tr '\n' ' ')" '
    function byte_digit(s) { return index("0123456789abcdef", tolower(s)) - 1 }
    function v(s, i) { return 16 * byte_digit(substr(s, 2 + 2 * i, 1)) + byte_digit(substr(s, 3 + 2 * i, 1)) }
    BEGIN {
        n = split(ratios, R, " "); m = split(pal, P, " ")
        for (i = 1; i <= n; i++) for (j = 1; j <= m; j++) {
            if (length(P[j]) != 7) continue
            s = "#"
            for (k = 0; k < 3; k++)
                s = s sprintf("%02x", int(R[i] * v(P[j], k) + (1 - R[i]) * v(bg, k) + 0.5))
            if (s == target) { print P[j] " " R[i]; exit 0 }
        }
        exit 1
    }'
}

check_palette() {
    local pal bg0 used_any
    pal="$(read_palette)"
    bg0="#05080d"
    echo -e "${YELLOW}Палитра из спеки: $(printf '%s\n' "$pal" | grep -c .) цветов${NC}"
    used_any=""
    local f
    while IFS= read -r f; do
        [ -f "$REPO_DIR/$f" ] || { echo -e "${RED}  нет файла $f${NC}"; fail=1; continue; }
        local h bad=0
        while IFS= read -r h; do
            [ -z "$h" ] && continue
            used_any="$used_any$h"$'\n'
            if printf '%s\n' "$pal" | grep -qxF "$h"; then continue; fi
            local m; m="$(is_mix "$h" "$bg0" "$pal")"
            if [ -n "$m" ]; then continue; fi
            if printf '%s\n' "$FOREIGN" | grep -qxF "$f $h"; then
                echo -e "${YELLOW}  $f: $h — чужой намеренно (светлая тема), оставлен как есть${NC}"
                continue
            fi
            echo -e "${RED}  $f: $h — не из палитры и не подмесь${NC}"
            bad=1; fail=1
        done < <(hexes_of "$REPO_DIR/$f")
        [ "$bad" -eq 0 ] && echo "  ok  $f"
    done <<< "$PAINTED"

    # Обратная сторона: объявленный цвет, который нигде не используется,
    # — это или опечатка, или забытый файл.
    local c unused=0
    while IFS= read -r c; do
        [ -z "$c" ] && continue
        printf '%s' "$used_any" | grep -qxF "$c" || { echo -e "${RED}  цвет $c объявлен в спеке, но нигде не используется${NC}"; unused=1; fail=1; }
    done <<< "$pal"
    [ "$unused" -eq 0 ] && echo "  ok  каждый объявленный цвет где-то используется"
}

# Палитра, но с именами: для сверки порогов надо уметь перевести #7cff6b
# обратно в "green". Тело функции «Палитра» читается тем же способом, что и в
# read_palette.
read_palette_named() {
    awk '
        /функция «Палитра»/ { on = 1; next }
        on && /запись/ {
            line = $0
            name = ""
            if (match(line, /"[a-z0-9]+"/)) name = substr(line, RSTART + 1, RLENGTH - 2)
            gsub(/"[^"]*"/, "", line)
            n = 0
            while (match(line, /[0-9]+/)) {
                v[++n] = substr(line, RSTART, RLENGTH)
                line = substr(line, RSTART + RLENGTH)
            }
            if (n >= 3 && name != "") printf "%s #%02x%02x%02x\n", name, v[1], v[2], v[3]
        }
        on && /\]/ { on = 0 }
    ' "$SPEC"
}

# Одна строка вида «red 20 orange 30 yellow 60 green»: цвета полос по
# возрастанию заряда и границы между ними. Сравниваются именно строки —
# так расходится не только число, но и порядок цветов.
bands_spec() {
    awk '
        /функция «Пороги заряда»/ { on = 1; next }
        on && /запись/ {
            num = ""; col = ""
            if (match($0, /[0-9]+/))   num = substr($0, RSTART, RLENGTH)
            if (match($0, /"[a-z]+"/)) col = substr($0, RSTART + 1, RLENGTH - 2)
            if (num != "" && col != "") {
                # первая полоса начинается с нуля: границей она не является
                if (n++ == 0) printf "%s", col
                else printf " %s %s", num, col
            }
        }
        on && /\]/ { on = 0 }
        END { print "" }
    ' "$SPEC"
}

# Полосы в блоке панели: по строке на полосу, в строке и граница, и имя цвета.
# Граница там записана как верхняя («ниже 20 — красный»), а в спеке — как нижняя
# («с 20 — оранжевый»). Число одно и то же, но стоит на строку раньше, поэтому
# печатается граница ПРЕДЫДУЩЕЙ полосы: так обе записи сходятся к одной строке.
bands_tmux() {
    awk '
        /level="\$[a-z]+"/ {
            match($0, /level="\$[a-z]+"/)
            col = substr($0, RSTART + 8, RLENGTH - 9)
            if (n++ == 0) printf "%s", col
            else printf " %s %s", prev, col
            prev = ""
            if (match($0, /-lt [0-9]+/)) prev = substr($0, RSTART + 4, RLENGTH - 4)
        }
        END { print "" }
    ' "$1"
}

# Полосы в приглашении: то же самое, только цвет записан числом. Файл —
# configs/.p10k.zsh: раньше эти пять строк были дописаны в конец .zshrc
# поверх подключения приглашения, теперь они лежат в самом приглашении.
bands_zsh() {
    awk '
        /POWERLEVEL9K_BATTERY_LEVEL_FOREGROUND\+=/ {
            if (match($0, /#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/) == 0) next
            col = substr($0, RSTART, RLENGTH)
            if (n++ == 0) printf "%s", col
            else printf " %s %s", prev, col
            prev = ""
            if (match($0, /< [0-9]+/)) prev = substr($0, RSTART + 2, RLENGTH - 2)
        }
        END { print "" }
    ' "$1"
}

check_battery_bands() {
    local pal_named spec_bands tmux_bands zsh_bands zsh_named name hex
    pal_named="$(read_palette_named)"
    spec_bands="$(bands_spec)"
    tmux_bands="$(bands_tmux "$REPO_DIR/configs/.config/tmux/battery.sh")"
    zsh_bands="$(bands_zsh "$REPO_DIR/configs/.p10k.zsh")"

    # шестнадцатеричные значения приглашения переводятся в имена палитры
    zsh_named="$zsh_bands"
    while read -r name hex; do
        [ -n "$name" ] || continue
        zsh_named="${zsh_named//$hex/$name}"
    done <<< "$pal_named"

    echo -e "${YELLOW}Пороги заряда: спека, панель tmux, приглашение p10k${NC}"
    if [ -z "$spec_bands" ] || [ -z "$tmux_bands" ] || [ -z "$zsh_bands" ]; then
        echo -e "${RED}  не нашлись полосы: спека «$spec_bands», tmux «$tmux_bands», zsh «$zsh_bands»${NC}"
        fail=1
        return
    fi
    echo "  спека:       $spec_bands"
    echo "  панель tmux: $tmux_bands"
    echo "  приглашение: $zsh_named"
    if [ "$spec_bands" = "$tmux_bands" ] && [ "$spec_bands" = "$zsh_named" ]; then
        echo -e "${GREEN}  ok  все три места говорят одно и то же${NC}"
    else
        echo -e "${RED}  ✗ пороги заряда разъехались${NC}"
        fail=1
    fi
}

check_contrast() {
    if ! type "$FLANG" &> /dev/null; then
        echo -e "${YELLOW}Контраст: не мерил — flang не установлен."
        echo -e "  Пороги и точные числа лежат в $SPEC и проверяются командой"
        echo -e "  flang check theme/digitable.flang (brew install digitable-lol/tap/flang).${NC}"
        return 0
    fi
    echo -e "${YELLOW}Контраст: $FLANG check${NC}"
    if "$FLANG" check "$SPEC"; then
        echo -e "${GREEN}  ok  контрасты и пороги сходятся${NC}"
    else
        echo -e "${RED}  ✗ спека не прошла проверку${NC}"; fail=1
    fi
}

main() {
    check_palette
    check_battery_bands
    check_contrast
    if [ "$fail" -eq 0 ]; then
        echo -e "${GREEN}✓ палитра сходится${NC}"; return 0
    fi
    echo -e "${RED}✗ палитра разъехалась${NC}"; return 1
}

TMP_DIR=""
cleanup() { [ -n "$TMP_DIR" ] && rm -rf "$TMP_DIR"; }
trap cleanup EXIT

selftest() {
    local tmp; tmp="$(mktemp -d)"; TMP_DIR="$tmp"
    cp -r "$REPO_DIR/configs" "$tmp/configs"
    cp -r "$REPO_DIR/theme" "$tmp/theme"
    cp -r "$REPO_DIR/scripts" "$tmp/scripts"
    local rc=0

    # Случай 1: в конфиге цвет, которого в палитре нет и подмесью он не является.
    local one; one="$tmp/one"; cp -r "$tmp/configs" "$one-configs"
    sed -i 's/#05080d/#123456/' "$tmp/configs/.alacritty.toml"
    echo -e "${YELLOW}Контроль 1: в .alacritty.toml подсунут #123456${NC}"
    if bash "$tmp/scripts/check-theme.sh" > /dev/null 2>&1; then
        echo -e "${RED}  ✗ чужой цвет в конфиге не замечен${NC}"; rc=1
    else
        echo -e "${GREEN}  ✓ падает на цвете не из палитры${NC}"
    fi
    rm -rf "$tmp/configs"; mv "$one-configs" "$tmp/configs"

    # Случай 2: в палитру спеки добавлен цвет, которым ничего не покрашено.
    echo -e "${YELLOW}Контроль 2: в палитру спеки добавлен неиспользуемый #abcdef${NC}"
    sed -i 's/и син равным 91\]/и син равным 91,\n   запись «Цвет» с имя равным "ghost" и кр равным 171 и зел равным 205 и син равным 239]/' "$tmp/theme/digitable.flang"
    if bash "$tmp/scripts/check-theme.sh" > /dev/null 2>&1; then
        echo -e "${RED}  ✗ неиспользуемый цвет в спеке не замечен${NC}"; rc=1
    else
        echo -e "${GREEN}  ✓ падает на объявленном, но неиспользуемом цвете${NC}"
    fi

    # Случай 3: цвет, записанный ANSI-тройкой, а не hex. Без разбора
    # 38;2;R;G;B проверка прочитала бы цвета lf и EZA_COLORS как пустое место
    # и напечатала бы «ok», ничего не посмотрев.
    rm -rf "$tmp/configs"; cp -r "$REPO_DIR/configs" "$tmp/configs"
    rm -rf "$tmp/theme"; cp -r "$REPO_DIR/theme" "$tmp/theme"
    echo -e "${YELLOW}Контроль 3: в цветах lf подсунуто 38;2;18;52;86 (#123456)${NC}"
    sed -i 's/38;2;0;229;229/38;2;18;52;86/' "$tmp/configs/.config/lf/colors"
    if bash "$tmp/scripts/check-theme.sh" > /dev/null 2>&1; then
        echo -e "${RED}  ✗ чужой цвет, записанный ANSI-тройкой, не замечен${NC}"; rc=1
    else
        echo -e "${GREEN}  ✓ падает на чужой ANSI-тройке${NC}"
    fi

    # Случай 4: порог заряда в приглашении разошёлся с панелью и спекой.
    # Цвет при этом остаётся из палитры, поэтому первая проверка ничего не
    # заметит — падать должна именно сверка полос.
    rm -rf "$tmp/configs"; cp -r "$REPO_DIR/configs" "$tmp/configs"
    echo -e "${YELLOW}Контроль 4: в приглашении p10k порог 20 подменён на 25${NC}"
    sed -i 's/(( p < 20 ))/(( p < 25 ))/' "$tmp/configs/.p10k.zsh"
    if bash "$tmp/scripts/check-theme.sh" > /dev/null 2>&1; then
        echo -e "${RED}  ✗ разъехавшийся порог не замечен${NC}"; rc=1
    else
        echo -e "${GREEN}  ✓ падает, когда пороги в трёх местах разные${NC}"
    fi

    [ "$rc" -eq 0 ] && echo -e "${GREEN}✓ проверка умеет падать во все стороны${NC}"
    return "$rc"
}

if [ "${1:-}" = "--selftest" ]; then selftest; else main; fi
