#!/usr/bin/env bash
# Generic, reusable BloodKit iOS & iPadOS .app packager.
# Works for any BloodKit app (internal workspace or external project using bloodkit!).
#
# Usage:
#   ./scripts/build-ios.sh --app examples/rows100k --name Rows100k --display-name "100k Rows" \
#       --bundle-id dev.bloodkit.rows100k [--sim|--device] [--background-audio] [--icon assets/icon.svg] [--accent 8B3DFF[,DARK]] [--run [--udid UDID]]
#   --version X.Y and --build N set the versions in Info.plist (1.0 and 1 without them). --entitlements FILE signs with them.
#   --framework NAME links another Apple framework, and --resource PATH puts a file or folder in the bundle. Both can repeat.
#   --icon takes a PNG or a layered .icon from Icon Composer.
#   --archive is for archive-ios.sh: a device build with the icon in Assets.car, and its dSYM beside the .app.
#   With --entry PKG.main in place of --app, it builds an entry point you wrote yourself.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
if [[ -z "${BLOODKIT_DIR:-}" ]]; then
    BLOODKIT_DIR="$ROOT/bloodkit"
    for d in bloodkit vendor/bloodkit vendor/bloodkit/bloodkit; do
        if [[ -f "$ROOT/$d/package.blood" ]]; then BLOODKIT_DIR="$ROOT/$d"; break; fi
    done
fi

# In generated apps scripts/new-app.sh may not copy the new helper yet; bootstrap it into the shared cache.
BK_HOST_CACHE_PY="$ROOT/scripts/bk_host_cache.py"
if [[ ! -f "$BK_HOST_CACHE_PY" ]]; then
    BK_HELPER_DIR="${BK_HOST_CACHE_ROOT:-$HOME/Library/Caches/bloodkit/v1}"
    BK_HOST_CACHE_PY="$BK_HELPER_DIR/bk_host_cache_7f435371455e.py"
    if [[ ! -s "$BK_HOST_CACHE_PY" ]]; then
        mkdir -p "$BK_HELPER_DIR"
        TMP_HELPER="$BK_HELPER_DIR/.bk_host_cache.py.tmp.$$"
        /usr/bin/base64 -D <<'BK_HOST_CACHE_B64' | /usr/bin/gunzip -c > "$TMP_HELPER"
H4sIAAAAAAAC/909a3fbuJXf9SsQzrYmE4myPZlpq8Tp8ThqJyeZOMf2vI7t5aEoymIlkQxB+bEe72/f+wBIgKRkp6fbbjfTRCSI
C1xc3Dcu2a+eDdeyGE6SdJjflfMs/VoMvus5jnOUpWWcloNwOi1iKeOpkPOwgJ8ojOaxyGbiu2WWTd8n5Y4Ux5O/xVGZXMeDIzHP
ZCkyapB+r3cGnRlkEd+JeSjnsRTxdVzccU+ZrYso7qumJI2W6ynM4sPV0J/3RQmQ8WoST6G1t4rLcLlMJn1x+va9AAiZZGlfRNkq
T5ZxUbeERTQXYTrVj8RsGV5JX4hxWhYJYLAEZHvrdApA/z38kEyKsLgbHiGecjjBhS2Scni9N3y9P49v3wxfw+LfDBFhuJwu3gxe
4wxvhjQHkKWXryfLBNYGd2W2SiJA807w+GEq4ltYloQpRR4XAyTEbJlFCyTPTSZW2TSWo54QeRHnMJjwfcBUxKlcww0RALC+g1ES
WUqaMi+SFGg3j5dLEUqZXKUr6COhc1iKfF2KEIaz/5RJeieiZZheDW+jYp0CdLICbGmCWQHbjZv66fDsezHLCpGlsZisk+XUh5EQ
Y0YK//Dkpbmxwzws58Jdy3i2XhJ8GQOuno+s1IPRVyIIZusSFhQEIlnlWQE4pmlWhiVsmOz1dFtxBSSQsb6PsjRaFwUszmdwqZ/M
orRc6hvkK+ALffs3maX6OqsgimpU6Bzf1jfrMqlGkutJXmQRsHzVclddlvEqnwE78YpwzTCpXs4nuO31jg6Pvh8HP41PTt8dfxQH
win2873B9Z6jnpwcH59BM3Z2M+nH6XUCtPev4tJ1vnsffH98ehbUPR1PAC1d7O3Ps1XsemIonM386nher3f6/bsfgiOYpNjZ2el9
pWRKvI6LIs38+RujiYhoN8GKruLUbpPlNMlaTdCz2QaccdVou5NDCbtst65TYOUptvXwYRLhRoM2iEDHiOeTUMZBGsJyzdbcE/fE
1WajhGXCtCCMhZv3xc5wx3tFnYoYuAWYXPwZ/r4Qe2Ik8le9h2q+6ywBlQYbGqysWbIiuerr63XZFzL5rziAp2Hn/BOYv0YXgdX8
MiUxmbk0CED3hfM76fTFRHfgcVNewDJOsad6lsyEm4o3Yl/8/vcCms9TMRD7l+LgQOz4O2bjHjeudjyrn9g114riCoIVJKCPbl11
F+lVPoeb6761KtSWerUozASTwLB7r+DnNYHD1YsXHqEK+Eer3MVxzpPLvmBwwGvX0/uQWLsy2GttRVmEURwsk9Te9AXgbOMW2reT
rl0hbXQgQKhAvppydXZyeDR2DEo/o+6//SaeEaDGmTv85d2HMRAERptlOWwS9oCtDK0BZjbMTG39jPb8olR/U9h9Xk8IXBkCRzrI
D3A9oWs14ixaZjJ2Z15zC6MsvwtQ/VgUkkVkU2QqS02TIl5l17GLLTz28Lk4glFgOGD9cIoaH2BAktMFWGLS6fO7aRGWYMjYhiMR
weaAhYjlXKzKZBVr0+LOYQiwuKLM1hGZvlkJ9g4HUb4C262bUJIpAVVahnciWwKQ54vnQyYgshZKAZGXVnMcnLw9/vjhV4PE0OO1
wU7IQBoY+F5Dw0IR+ucThBa/weXRyfjwjK7OTn78eNQXu9++fGmMi8A08L1gsiep98qYRTwwcyFlJ+vZ+bfffPP1t5dKgrUIG7gs
WPbw/maOjofr4toKoBQM3ccxWKUA5eHa80DKd/V2mYNms1k9lDEctr8WqQligt0A0E2RlDHrHZgClB/A9EFKqYfnoo6AFs97ZY2A
1LgRrw+YGLQQXP8EUF9oMug/iMQLmKgeoX5OVF14CrBXP2SlRsTWozNtK7pX3bgJ9aF4dtACULuTLVpKhFYelPFt6TbVgS0j2EWT
cIOE32yX8HUpXRwFtN02uSW0VuEiDmIJRiB21Ww2OtJStvxknaJbhw43rwHw637iyVfw+JXIUR3fW/uAUGAd4D/Qburm4sK8+8p6
VIIZwaVFLnarl6aXHMGIdetDQz8x9adx3tJRoEqwPejYCDAacdlQYHEuO7qCh2NvGcy2ktW2GVBOYe0d9WupDh6DlQePYGPZYABi
xnu9yTxkh6Iwt5okkBfo1WwDtB0BaWtjT6tDw3f+x70/7V9a3sEC/ALAD5aOfgy7CUSHUUPLzFBNuzhKpV74hjG1NEzL8cCeXkvT
pOhn0DPT07hIiWNazcUOTEKtg0F6aasuLfn7FSRAPdMMB3sMsck6rvtbDEKij0CgyPab7AisbZJST0Zz7DJm78lfQkI2dSYYQ94p
oi8EX7PkVlsl/ae1n0h9W3EqTIYtTGqd2OYK0JCmbtRCl1qD2MxmNtV9FAeyv4dSuAqTtNvH6/Sf4+XMcmHJidu91LxpdGVj3vaq
xh/PTn51OgCQqlb39+/OLJniEcnxoktPXGVlhkrwBpySV73KrGKEHHDUSkyL3iZiDlJKrQ57m20UwJ0AiI8/fvhQ22iIFQNs3e3T
5ZgvKTIObrJiWvPuI66vrWubTrAziBztBOsp9149AjK2QMZPACG8KyhrFQZoW+bVCF5TSlXQYc8DokeRBcznr6rJmLiqS9PSP4On
zf1UQkeJI2BcDBcjSlrEsGlTSiqFEFVHi/CKUhIr8dcEhIUTHuDISm6kRe5Ikd2kQlkb6qOjy2V2BToshG0ryfGSvjibV14r5Sy0
dyuBztexSDOI+6N5hROmJHjeLF2qrAkApuIKcziIL+CTzWofFhZcB1gseBxVOYNZmg2u0vUgSVErDUKJBHxDBGxTBwcymB0V8DNj
T1FUiJe8TcDPbGjuXV2NOyWMRAVD4fNv9ir7w5ExueN4XVkVvDENFxpNNJjnL3f/9C0wZGWGuaEZDKve1XB1A0RKQ7iTw99JP4O4
iDRC35yvGsUw9WoY0/jDOHiL4+Bv51C0YRFmeQyUToLj99rh7FJE1t5Y4o+ef8Ky0MkDmWPKGSq0bb1/+IvTEMsMNc8ubj9cYTLj
DUF3ClhTBbKHQ1LKwJf22HVUWVPC8Ly7JyBaJMTGyFwrxuq1Qsp2BGlq7nFJQ/fN7bLtqZEFcOZJ6WjmYzWPGrXuW1s+1jy9L9uK
L9gGXK0Sn/t/yr5YVjTuMrrvx7+atKji073d/ZfGQJXINOJOWB8o4skiwJR2wGnc30n83/Mh5ylg1j/Tv5ylMGSHXMQ60NJxpvdU
7rCdsGb0ZXNL7YSbY8+agzR9rFnTFTN9Nek6sCY7uNkwCNqw7kG0s9Y1iBEIms0PHY7hRn4npT8Yb+N3kzOjfxZn/vtoDKbgdo2h
sBwZ9uxvGQw1NUMx1bJ7+bhjqDwn9K8YyoMHSuq4Abyob1+2/EeASaOwVEB9Ubl3TdjG4OCSGctrjuIglz86wp4ViJjkjG/jCEcg
R1sBvHrEFJp8BL7X0lZdJ+PDD8EvRyc/fmxauGfUmUIBvMJonYCd6niSHf2Gynv+PA2hFx63ZZGrU1y0FcA8evWuSpQYc6Yhb6h+
hNMZweV2xx+Ak8um64t/kGLXLo7Vh06asCJeyvjLaHT04fDjX7+cRhwM/DvSiP7N46LICteZLAZolwZ4QunYce7e/h8w0sWDrV5v
GoPnl8TuSl6NkLGBnd8I52N2Qn2dUa86rXRnjmXsRuIegB7QCoDCOZB30pflFKb3eLIwgR07vUNVMr5NSnfPU9NhPMF2D5XRiM7x
aFqYfqQk6G7U1DjY169BaZnywJFruLgKy5gtjsOTx7dRnJfi+HSM3VpjOU61chlBUFQEfIQuMTHECPVFvgxL2KBVTZZlIstzuLlU
WAIeKi/NOGGwPhSOir58OlNUCM2ydTod1SMA3PllpQdXmL0vYn8GPhQo8cItnEijdCGfj+DvxbnrP/+zd3EJ9OacKfQ/9UYWL0lj
HGBVt9hx3PP/dC5feA7Y2ZV/VWTrHDbCAFOCgaeoU3mTlHOXwtNR2yLjCvwwBwdj6kpP67A0K9XimkRW64M+mpIY8zpJJh0TawBF
Ysh6AdyGSKE1dFZhVB3PBjA//ACGl7VYZzKYJoVK8Q15BlPoVQc/oR+3sTacNsdpZVaU8dTVva+W2cR1niMxOqhRxKg1ZjjX8D73
Me3z4LR6JTPqiDTS62oP1SIugDB5v8LDnglE5hC3xkVfrNPk8zq2jmYZ5ynE2z7G9eBsSpcG87S0yXm4/8237Gtskjc86FPH/z73
dxkDZAiWPHIsnWICgXcIe2XzXTRfpwtcIjHvMlxNpuFIzEhcXfBQXov9XQ88XKfJWHN/nU9BeF0awTOXNvfn8e00uYpl6eq1BJqT
aCPldFHLZrUWBV6bCmSgTN6iw/pDGB2f/uL062dJPs/SWCarNYycFdgp+YRNp1VTqzcysO52fKqeP1D5AaAExmC6qBAus2wJqj9J
A9hKzLiZOJfrfBmjOujzpfhNfMwo+1wW6lqpmml8jedzjVqHt+Ofxh+OP41PgrfvThxLJAGgpjRgEq6XJZm5wzxfJhFXjAx/wZQR
st1QlSrJ4dv4Ol7CZheWCMHMxAWJRMKr8Rp7yTiqZ7WpArtt97OUuw1cF474YGCiRQB+KwQK7rnpwgDKA/Cn4ggdVWeQO5esEQ/O
ijXQDk9XAezgG8/HRFSuOLk2nWQZxvQDRNiEisPrz1mz6PWjBwfLx9j2k2JFTI7MnPsWa3oPvm5CPGu6ws3p2/fSoXN/nIxcGzWf
jMsySa/wSAa3n9umi0CdxldtqFURNcqvWZuDzQ2zEHFmT2sL6I92qOrctgYIYBoEwKDLJMi8SRocr0/gXrt32ewtc6bFqVq0jzVH
jtelRus1kiKTpdetSA1ayby7R01hWXb2oFNXdayKScvO7T/Tgq2k6C3zvX8bVSLfcCkb+914qjKGgHxRSuUogNPVcBRmuI2uXoLK
uBukaMmWJjoeMWLMDyjMGIGKlequPLkPsoRmCBQTgAVUrhBgLpfv0dW9JOtc8kDnu32xe+n1GhLW8r065zBgtUlDFUrq0NW9vX61
a0qv1mo1SWfZRq1a+2rksZIRBHoYVWRDkF1DSd/DSA/MhgQW4Bigt/sm23Qpda/tt4Jdw5gBB/OXWTiVbo2E4ch6nqloEYiVOw3N
5wTIDC7dUyVbU2AV4RD03EEBAIcWlSI3cOqbmnrbFWAeStlehhpwi3a2kDlvRpuooweoQPq8tXg3z26waaBqTQHZBpdgGHFgzAeW
Dg+gOhX917s1tK3zNy+1XpQDfkea3aj9tlZeUe4ft3aWdWp+8tpPz94e/3j29KX7Eix8iekH6XoQfT5CCnOVW4hRy4y/WpDpCLGi
VCqMqK42yBZ0W3N0ucopbK74Hg1KINezWXIL8aQPz/17UE/A8Xkydb0Hx4L1jRwpydF0vcqle6+EY9SWDCCtloCR3mVNd9VaXT8Y
ogc4FDHY6yh2SxT3GuXtAWUlM7X24imrWZTGwiLqNawFPPSNQSZxibrC2mh1yeUP6oaKsI1AsqnyqgdK8akoEj2zjli3RsDyHlUP
Q5clseukmaiiUuGvKOyXOlpLRXfYW1AERM5HY0w1l4qaMejBCI3Me9OzhNlnziqREjSwWfIu7gFM80yb9LDotqHwtkc8VUQCPp1V
h/xwsXuviYXXaCn4h3gJLnHL8Jf3C69qVrvYdcChQkdBK3yMZtHPp9NkKkih5hRdSNpklEfhsM8xq7hTgQFPv37/7uwNGIjKLyCo
xipcY7wXwgE0vAYe+eKqDp3tPaw8zcVV19ZUk0xsOJyk3alBbRyTjODkrkRF5fk61uvgHHJbFQN1ITBz+CGQHBmiTextmJgMuA0j
VampZA/Ft+Gcgc4m9wwDTtTxmIcwsJ1WZIaOls1/YmZi6hcqKdGZksCNqreJT/x9VrWMFr4Pgnj5c2eD96yWqBMReb0VhIemQM/O
guRANhCM5Bo0dUac7IcyyDMJOt7r2iwe5+/arPxLmQaDcsU4XofapuxbDI6a3rghTEQ00O/JqJ3U7QFcy2S17XH9zJiRDCFvPz7u
IosGA8Lg5WOUMRM7q7wWa2SElckJ5KVPtP50NmdZ+lpJa5tFRhAjHzAW8d1mG2UYITZrJB0qH5NlZdPnhsHOR/uXfIV6B3W6Q844
6dUB61JWQPiWD6ZZYRyfnY5WRx/7OOa6sHefQNVa+E2gANPhLqGLKI7qJJdrIehgPx7VU6mv8AWnvrDRCK/p5Q96E8nFf/qq5cPx
0ftg/IvXTIoGFh46S7QFOXAmVXbTRpA6S6SZA1147cql7AxzTADeZSVSKvIsogBFrW0W+U2YmhGttJzCMKSiNo0qomSePmgzwh0b
KsrEufGojpHMTpWfi5GRRrvekK/0O19Yjy/ZL7WSIZiqZWmvnHFV/2brRKrnNxeFgM1ECTow2NHn98rcDr3ame7SE/jyboW/qDgb
RzYtmG1xdUuvGSynVmBy01NdeMPpRzcENYGrGcl76iCRysds5l9j3X7k1ECm+89sqMJsUqaKnSiioLJLiCesoTYFFxGW3PEba/7N
PIlgTVHEb4l1Z2XqWAz4xD2PIgzgjvcdroWhNANGDR5fEereJZaNQqBoEKIZY/ACvJbomsuu5BKdt9Twqp/CxttZuMWYyczmZSQI
NYBYKj7tYnDqsk75ce/v4fBtnN0MsDQ3s+Zcp3zsF2DRiYv1fR0nAlyLoY+jsALBqPrGI1c8zEdYzwpOsIXOX8EPv7hwuDxSVVx0
QKiZtO/E0FR+YRMlwbc+9rfkx1uDdA2w17OOMzlKwAISRRh6AbQqBkFWeuwYE38q/oQFUwkTBCBKZrJllupeeLxIBUBV0MiPX4td
I6/QAbEVwD42nGTTOwV9zp2BlCN+VmYLUPKdp6nRuuhs37TtOI2xiagZsAmIbrJCtJEJGvAKBb1/kbfpCU/yOHuoWgcq7rcwAqGU
OW5VR/Z+3WEdmGZ6eltuNP8AoOe1DQ8014Ts4MKNeHZTwoBsIvuFSCqOYSjF+Bjvhkusz8ByJ1e/i6LzLVXqpUsSEALjGUt2ai9E
j2UE8Kp6RJ8P4C0ZySqcB5Hs5EcZx+kIk8q6HQOVWrtTQgXRaaVLGgfILZq3tDqVsbcQnD5N+xLw1MShmOJZQlHy0VBFgxd0yBDn
rdQ0kgeUmHrpJuCim1qUK7RDzEI47+0z9GuiLgyy7TiRIQ87IS3UsQ0jQyT9diJiFz+cTl0AMXKEtWKG8APmfbgo76HHgx1SQTcj
5wcsFGQpsdGSS71aYVQzpWdwKVZ5LFU3XSionzRZm8rORsbZMRZtXwfAuUU4ElgiUB+KEPdjn5H2/qvoVFM7WlFdRo33hmQ2vtig
80vnzuCHH946qvKX3aFKavh1Dm7EolDTe9Jr86qaEV5NXSyLMRoFYvSA3x5uVCKQ8LDzBBuEiA/UDsA+0ccCKMdDtRrQQskH7VIB
pShFGpXGFwWqRzrkruipNtw+GEDnEKhGZD+Av7i0KabpjT6f3n0a95+S5K8sZeEzX9HbHVgdalhMKrE6Wad4HkDSC+vWX+ug9YlZ
CNfT0UV6X/iMDXIrs+fndRIt1BHWv19KuvJ9+lUODvPRzfRcZ2Lz8tHkNI2lpb1OEP4/yvVZKzQyff/SbFgjddWgkYnxSqFsnpdr
E2vl7Wt+UnoL2VhzcL8rxa7z8Ztz7Jd2XpQZ75FD+JzP4L1GdIOH4bVR2ZpKfRjd10fw1Y0+n68aIt3wxAirLUhfiaq6QQWpQ/xW
UHUEvsqmyUwVEfGr5/wCGhVCDFhXiqsw9/UZeqkO0YOtp+cWMZwyGjkY9fbV/uCu3PJOMI+X5rmf7RE2Ulh47KHqU6icoDuZZWY/
zw5P/jo+OwV0743ysbBYfftyAAgu4wG37n3j7xLPt8vIzM4gBnt/8F8O6g4PSgdTOS0xlVuzKWlBzaDTeLK+OvhLCI6PZ1W4uc4A
WRmnp7nI7DKUY/D3ANT+QbT/NT2egaGNEMzRKQyLFZ67MOiV01elKjAxJ4/5YHXwM8gxAf5MRrAL+Geqy1UjtOo+rdHe4fbirn7S
HjMqatSnVe0iWNNAfdAJX2gAOdffNvI/ghWnAIisTZKWI+2UG18GIp83nEhyeXEAH6dhVqHPW1FtNfAcXOszRN0GlxxsEiF1K9+x
+KtDOvoQEh+68xzGOVxNAQbX99qyGQm2KuuCyhwtHuCvXq+re/Wx9efg+D24eHD1C75t1/QHPsUFpfqzVLsEdGLKLyjd12M9iETS
ROgxYZmpL05hoe0PKEGAJcKqF0ggfnxEKZfPSrI/10a94VY8on8NYgE9eDijTgNUJp2Zt/PSoC1h9A2nsu2j2B2xo/Q8TfjgdCuB
89H+y8vG9N3pdORLfWShsTRLhzotgXpx1qoKqifprgqqavIQtFUbxBQjpmFB4n7nDr2w6VySUAHZqgpqZAYfnGfDfbjodBBoyK6k
rVnT1nBCsOi8czD61s1G/PCdVaQl98DgwMfXBlD9+xmoA2MWcr4K/FhGxXMdDo59oAIGDc0Tfo6NPu6WkLkqYnodeaJekw5BFKCx
+iRfa0x+CaJ6e/BkfPrjh7MDfF+qo9aRX4bAiJHjEb1qaHEuvY5ycn6rqve0MtUqKQo81zf86UaRydNFbxpLdVymqycbZ3/GAF51
KkeP1ZncU08D6vMs+yRMq2R8OfyA8NnAuDwKfQrpQJBZ5EQLsFBA37lA2MrLrrjS1UM2eO0RTjOCA6/KET1pHnpvunMeevKEqSjm
ren8JceQPg6cZujUbDiP1NU3iuYNOdbUxGu14oaU6R3AnW24kzph0FGx3nh/DZ03+yBGf4rCOovhRjvrQxEEkVZ/UBA5EK9d/grJ
gePztxfBY4EtOuBchNRnyM1EJx7JVOzRdbbV3Z338tHulLTopkf7q2p2vbpOOZAv+sPh0fHpL8Hb8acPx7/+MP54FrCnig4n+aIP
Lb8LHSr19pz9ASp+g6qVnWzU9NM5yMLVaahG4siOcuKV3hNKtGBDq1eG+2bSWpvQePUAEtiuxjf6a5Gq+hfhjT91nn7k2p2QU7qN
1KFyvgF/cLXAr5nmKrFmJNO8zrFTdvOa+eecX7btBHE3rUtxlXEOiId/7L/gBJ51HNgmmT6OUyUf7brMTWYGNUs8QoOZZp/Dkfju
w3h3d69zFmaf6oUwkK4Y/XazCymw9tdH/bM5OjqfIA4c38bRGuIhdxXe4uc5FnEhD1awyj/2BTS5e+TwRvk6iLI1WF9SDC9BdhHR
HAboOo4EPw4f+aswxxO0RWUh206VkoE2L7NSKlZlEavT2uQKKB8H6r3DbnJSmWS1U9y1MWlYtA6fw6Kp8MLCZmpMj+K66EU5Pmxu
yI9pZFCO2jbFzrc3z7RDrCgsIlmfZm/yGzHfq/Fpn3HXikOWX1IoTOJgmWitVJ8CYGnhLQBNmmxXYnKDClP5P1wLvdcHcS9h3Gcf
og+RufpoSmXrN7ysUkSzSrthRrFWAfcwdscLhURaWc5qF+nJYEb1Ac7bp3Fs8tgFChsYoK/dNBv2CySGNK/xak2nh6De3m57CPpl
mk3VGv+7/gflzd3rjioDswicMgKf1xk4/tdeb3PwgBkQ1yFXyqEKKXKq+P0gCiw6gdlZOPzp8N2HQ1DQB3uOZ72lbXzf5OD+M3rv
VelLswt9dww7ae/I29j18OTo+3c/jXVnzQRd/d+/O9PdKN+yaUis6dEdVVzQ2blmCOxds8/GvrS9VV/+wMJGJI5/PDkan2LvKkdQ
2YsmUHxLn6k2KCwsUgpevbCQFg2u6xoRvxl+cOHcKzI8jP4DWy4cZ2NqpCPLXOURviwkq0vnTmIVQfIX02/DiD4Nix9DpyqRyR1+
hRl4HOvwkxJcw/VyKtIYv1uL36+ZxcUr/g6JuE5C1Tf2N6H52NsdOrmkcgUjUXEptGEkPRK1tT1vab0tAtNvK/VusdnWsVN4tgFs
FqENUG1B2jb8BnHaALJFqLZBdIvWVrS2C1gb9B8iZR0Y7Ziy1hQ1Z8eGuNQ+tvmW0JcUqu0aOWzMx/yj89dPST8/lh6yctL9Ku/d
r7PifTPt3ZEyCrpSRR3jmEoPJcu4JcnpbXfPuKf0NhFYidK/jsjB/x3ybsmdddKPPnZqEyjM+cCCqXhYXK3x/xrjE94VKleHfif0
ybFMJsBogh5Kmv3AgT1xMIr+vE6KeGrYGrt0VZ3toKcMK+OTLNpI86w45yoLmohncXGEWioZh1Bh6TqDgfHifTTPEmClg3PzpP6y
E7fusRb0Qawnd+cCmSd3Vyd46qsJB+okbxtEdcL35DmIq7aOSUd96NnTZzsPwACj417CuBaYjMtAYSrd2TqNDu6rLRyZh3VqP0da
+RkbOzLl9eEcd/JSZ39J1ICluAAP793K/amlDtP3dgbKeKZFlayMcbjaJYq1jGr5oxsihudt/BARzwarp0G7Xg+lLMpt1FRf+P2k
kdhwGDcSELtFD744woi64xTO3/ShJfPLTiDSQKuA6uGDgPJ/QYACHgTqozutzzKx+Hu9/wEFHLHPxmgAAA==
BK_HOST_CACHE_B64
        chmod +x "$TMP_HELPER" 2>/dev/null || true
        mv -f "$TMP_HELPER" "$BK_HOST_CACHE_PY" 2>/dev/null || rm -f "$TMP_HELPER"
    fi
fi

APP_PKG_DIR=""
ENTRY=""
APP_NAME="BloodKitApp"
DISPLAY_NAME=""
BUNDLE_ID="dev.bloodkit.app"
MODE="sim"
BACKGROUND_AUDIO=0
ICON_PATH="$ROOT/assets/icon.svg"
ICON_SET=0
APP_VERSION=""
BUILD_NUMBER=""
ENTITLEMENTS=""
ARCHIVE=0
NON_EXEMPT=false
PRIVACY_MANIFEST=""
FRAMEWORKS=()
RESOURCES=()
LAYERED_ICON=0
ACCENT=""
OUT_ROOT="$ROOT/build"
DO_RUN=0
UDID=""
SMALL=0
DEV=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) APP_PKG_DIR="$2"; shift 2 ;;
        --entry) ENTRY="$2"; shift 2 ;;
        --name) APP_NAME="$2"; shift 2 ;;
        --display-name) DISPLAY_NAME="$2"; shift 2 ;;
        --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
        --sim) MODE="sim"; shift ;;
        --device) MODE="device"; shift ;;
        --background-audio) BACKGROUND_AUDIO=1; shift ;;
        --accent) ACCENT="$2"; shift 2 ;;
        --icon) ICON_PATH="$2"; ICON_SET=1; shift 2 ;;
        --out-dir) OUT_ROOT="$2"; shift 2 ;;
        --uses-non-exempt-encryption) NON_EXEMPT=true; shift ;;
        --version|--build|--entitlements|--privacy-manifest|--framework|--resource)
            if [[ -z "${2:-}" || "$2" == --* ]]; then
                echo "error: $1 requires a value" >&2
                exit 2
            fi
            case "$1" in
                --version) APP_VERSION="$2" ;;
                --build) BUILD_NUMBER="$2" ;;
                --entitlements) ENTITLEMENTS="$2" ;;
                --privacy-manifest) PRIVACY_MANIFEST="$2" ;;
                --framework) FRAMEWORKS+=("$2") ;;
                --resource) RESOURCES+=("$2") ;;
            esac
            shift 2 ;;
        --archive) ARCHIVE=1; MODE="device"; shift ;;
        --bloodkit-dir) BLOODKIT_DIR="$2"; shift 2 ;;
        --run) DO_RUN=1; shift ;;
        --small) SMALL=1; shift ;;
        --profile) export BK_PROFILE=1; shift ;;
        --udid)
            if [[ -z "${2:-}" || "$2" == --* ]]; then
                echo "error: --udid requires a simulator UDID" >&2
                exit 2
            fi
            UDID="$2"; shift 2 ;;
        # For dev.sh, in its own copy of the code: keeps the bundle and the compiled host files that are still good.
        --dev|--dev-release) DEV="$1"; shift ;;
        -h|--help)
            echo "Usage: $0 [--app PKG_DIR | --entry PKG.main] [--name AppName] [--display-name Label] [--bundle-id id] [--sim|--device] [--background-audio] [--icon path] [--accent RRGGBB[,DARK_RRGGBB]] [--version X.Y] [--build N] [--entitlements file] [--framework Name]... [--resource path]... [--out-dir dir] [--small] [--profile] [--privacy-manifest file] [--run [--udid UDID]]"
            echo "  --background-audio  Declare the audio background mode in Info.plist."
            echo "  --framework Name    Link another Apple framework, such as MediaPlayer. Can repeat."
            echo "  --resource path     Copy a file or folder into the bundle, next to the program. Can repeat."
            echo "  --small             Optimize Blood code for size instead of speed."
            exit 0
            ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

if [[ -n "$UDID" && ( "$MODE" != "sim" || "$DO_RUN" != 1 ) ]]; then
    echo "error: --udid is only for simulator runs (--run --sim)" >&2
    exit 2
fi

if [[ "$SMALL" -eq 1 && "$DEV" == "--dev" ]]; then
    echo "error: --small is for release builds and can't be combined with --dev" >&2
    exit 2
fi

source "$ROOT/scripts/app-metadata.sh"
bk_profile "setup"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
HOST_PRIVACY="$BLOODKIT_DIR/ios/PrivacyInfo.xcprivacy"
if [[ "$ARCHIVE" -eq 1 ]]; then
    bk_check_archive_input "$APP_VERSION" "$BUILD_NUMBER" "$ICON_PATH"
elif [[ "$NON_EXEMPT" == true ]]; then
    echo "error: --uses-non-exempt-encryption is for 'bk archive ios'" >&2
    exit 2
fi
if [[ -n "$PRIVACY_MANIFEST" ]]; then
    MERGED_PRIVACY="$(bk_merge_privacy "$HOST_PRIVACY" "$PRIVACY_MANIFEST")"
fi
APP_VERSION="${APP_VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
bk_check_version --version "$APP_VERSION"
bk_check_version --build "$BUILD_NUMBER"
if [[ -n "$ENTITLEMENTS" ]]; then bk_check_entitlements "$ENTITLEMENTS"; fi
if [[ "${ICON_PATH%/}" == *.icon ]]; then
    ICON_PATH="${ICON_PATH%/}"
    LAYERED_ICON=1
    bk_check_layered_icon "$ICON_PATH"
fi
# Other tools run in other folders, and take a name that begins with a hyphen for an option
absolute() { if [[ -z "$1" || "$1" == /* ]]; then printf '%s\n' "$1"; else printf '%s\n' "$PWD/$1"; fi; }
ICON_PATH="$(absolute "$ICON_PATH")"
OUT_ROOT="$(absolute "$OUT_ROOT")"
ENTITLEMENTS="$(absolute "$ENTITLEMENTS")"
EXTRA_FRAMEWORKS=()
for f in ${FRAMEWORKS[@]+"${FRAMEWORKS[@]}"}; do
    if [[ ! "$f" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then echo "error: '$f' is no framework name. Write it as in MediaPlayer" >&2; exit 2; fi
    EXTRA_FRAMEWORKS+=(-framework "$f")
done
DISPLAY_NAME="${DISPLAY_NAME:-$APP_NAME}"
if [[ "$DISPLAY_NAME" == *[[:cntrl:]]* || ! "$DISPLAY_NAME" =~ [^[:space:]] ]]; then
    echo "error: use a nonempty display name without control characters" >&2
    exit 1
fi

GEN_FILE=""
cleanup_gen() {
    if [[ -n "$GEN_FILE" && -f "$GEN_FILE" ]]; then
        rm -f "$GEN_FILE"
    fi
}
trap cleanup_gen EXIT

GEN_LOCK=""
bk_profile "gen-entry"
if [[ -n "$APP_PKG_DIR" ]]; then
    PKG_ABS="$(cd "$APP_PKG_DIR" && pwd)"
    PKG_NAME="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' "$PKG_ABS/package.blood" | head -n 1)"
    if [[ -z "$PKG_NAME" ]]; then
        echo "error: could not parse package name from $PKG_ABS/package.blood" >&2
        exit 1
    fi
    GEN_LOCK_DIR="$HOME/Library/Caches/bloodkit/locks"
    mkdir -p "$GEN_LOCK_DIR"
    GEN_LOCK="$GEN_LOCK_DIR/gen-$(printf '%s' "$PKG_ABS" | cksum | awk '{print $1}').lock"
    exec 7>>"$GEN_LOCK"
    while ! lockf -s -t 0 7; do sleep 0.02; done
    "$ROOT/scripts/gen-entry.sh" "$PKG_ABS" "$PKG_NAME" "$APP_NAME" "$BUNDLE_ID"
    GEN_FILE="$PKG_ABS/src/bk_entry_gen.blood"
    ENTRY="${PKG_NAME//-/_}.main"
fi

if [[ -z "$ENTRY" ]]; then
    echo "error: specify --app <pkg_dir> or --entry <pkg.main>" >&2
    exit 1
fi

# The oldest iOS an app runs on: for the compilers, Info.plist and the asset catalogue
MIN_IOS="17.4"
if [[ "$MODE" == "sim" ]]; then
    SDK="iphonesimulator"
    TARGET="arm64-apple-ios${MIN_IOS}-simulator"
    OUT_DIR="$OUT_ROOT/ios-sim"
    METALLIB="$BLOODKIT_DIR/ios/shaders_iossim.metallib"
else
    SDK="iphoneos"
    TARGET="arm64-apple-ios${MIN_IOS}"
    OUT_DIR="$OUT_ROOT/ios-device"
    METALLIB="$BLOODKIT_DIR/ios/shaders_ios.metallib"
fi

APP_DIR="$OUT_DIR/${APP_NAME}.app"
# iOS puts the executable and all resources in the same directory.
EXECUTABLE="$(bk_executable_name "$APP_NAME")"
case "$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]')" in
    info.plist|privacyinfo.xcprivacy|assets.car|appicon*.png|_codesignature|embedded.mobileprovision|pkginfo) EXECUTABLE="$EXECUTABLE.bin" ;;
esac
BIN_PATH="$APP_DIR/$EXECUTABLE"
# A resource must not take the place of what the bundle is made of
RESOURCE_FROM=() RESOURCE_NAMES=()
if [[ "${#RESOURCES[@]}" -gt 0 ]]; then
    CHECKED="$(mktemp "${TMPDIR:-/tmp}/bk_resources.XXXXXX")"
    bk_check_resources "$APP_DIR" "$EXECUTABLE" "${RESOURCES[@]}" > "$CHECKED" || { rm -f "$CHECKED"; exit 2; }
    while IFS= read -r -d '' from && IFS= read -r -d '' name; do
        RESOURCE_FROM+=("$from")
        RESOURCE_NAMES+=("$name")
    done < "$CHECKED"
    rm -f "$CHECKED"
fi
# bk.json is beside the workspace that is built, which is not where these scripts are for every app.
BK_WORKSPACE="${BK_WORKSPACE_ROOT:-$ROOT}"
# All that is in the bundle next to the binary. The Info.plist is written further down in this file.
ICON_HASH=""
if [[ "$ICON_SET" -eq 1 ]]; then
    case "$ICON_PATH" in
        *.png|*.icon) ICON_HASH="$( (find "$ICON_PATH" -type f -exec cat {} + 2>/dev/null) | cksum || true)" ;;
    esac
fi
MADE_WITH="$OUT_DIR/.${APP_NAME}.made-with"
MADE_NOW="$(printf '%q ' "$APP_NAME" "$DISPLAY_NAME" "$BUNDLE_ID" "$ACCENT" "$BACKGROUND_AUDIO" "$APP_VERSION" "$BUILD_NUMBER" ${RESOURCE_NAMES[@]+"${RESOURCE_NAMES[@]}"})$( (cat "$0" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/accent-color.sh" "$ROOT/scripts/bk_app.py" "$BK_WORKSPACE/bk.json" \
    ${PRIVACY_MANIFEST:+"$PRIVACY_MANIFEST"} 2>/dev/null) | cksum || true)$ICON_HASH"
KEEP_BUNDLE=0
if [[ -n "$DEV" && -x "$BIN_PATH" && "$(cat "$MADE_WITH" 2>/dev/null)" == "$MADE_NOW" ]]; then
    KEEP_BUNDLE=1
else
    rm -rf "$APP_DIR" "$MADE_WITH"
fi
mkdir -p "$APP_DIR"

bk_profile "shader check"
echo "[1/6] Ensuring precompiled Metal 3.1 shaders ($SDK)..."
if ! "$ROOT/scripts/compile-metallib.sh" --check --bloodkit-dir "$BLOODKIT_DIR" > /dev/null; then
    "$ROOT/scripts/compile-metallib.sh" --bloodkit-dir "$BLOODKIT_DIR"
fi

OPT_LABEL="3"
if [[ "$SMALL" -eq 1 ]]; then OPT_LABEL="z, full lto"; fi
if [[ "$DEV" == "--dev" ]]; then OPT_LABEL="0"; fi
bk_profile "blood staticlib (opt $OPT_LABEL)"
echo "[2/6] Cross-compiling Blood entry '$ENTRY' -> staticlib ($TARGET)..."
OPT=(--opt 3 --lto off)
if [[ "$SMALL" -eq 1 ]]; then OPT=(--opt z --lto full); fi
if [[ "$DEV" == "--dev" ]]; then OPT=(--opt 0); fi
# Debug info for the dSYM. It is stripped from the app itself.
DEBUG_INFO=()
if [[ "$ARCHIVE" -eq 1 ]]; then OPT+=(--symbols); DEBUG_INFO=(-g); fi
"$BLOOD" build "$ENTRY" --release "${OPT[@]}" --target "$TARGET" --emit staticlib -o "$OUT_DIR/libapp.a"
if [[ -n "$GEN_LOCK" ]]; then
    rm -f "$GEN_FILE"
    GEN_FILE=""
    exec 7>&-
fi

bk_profile "host objects"
echo "[3/6] Compiling BloodKit Metal 3.1 + UIKit native host (0 warnings)..."
HOST_FILES=(mac/bloodkit_metal.m ios/bloodkit_uikit.m mac/bloodkit_audio.m mac/bloodkit_net.m mac/bloodkit_path.m mac/bloodkit_dev.m mac/bloodkit_db.m)
# Host objects are cached per build mode, SDK and flags, so variants never share an object.
HOST_CACHE_KEY="$MODE-$SDK"
if [[ "$SMALL" -eq 1 ]]; then HOST_CACHE_KEY="$HOST_CACHE_KEY-small"; fi
case "$DEV" in
    --dev) HOST_CACHE_KEY="$HOST_CACHE_KEY-dev" ;;
    --dev-release) HOST_CACHE_KEY="$HOST_CACHE_KEY-dev-release" ;;
esac
if [[ "$ARCHIVE" -eq 1 ]]; then HOST_CACHE_KEY="$HOST_CACHE_KEY-archive"; fi
HOST_CACHE_DIR="$OUT_DIR/host-cache/$HOST_CACHE_KEY"
mkdir -p "$HOST_CACHE_DIR"
HOST_ARCHIVE=""
REAL_XCRUN="$(command -v xcrun 2>/dev/null || echo /usr/bin/xcrun)"
case "$REAL_XCRUN" in */_shims/bin/*) REAL_XCRUN="/usr/bin/xcrun" ;; esac
# One process prepares the shared cache and then checks all host depfiles. Bash 3.2's -nt loses subsecond changes.
HOST_PREP="$(BK_REAL_XCRUN="$REAL_XCRUN" /usr/bin/python3 - "$BK_HOST_CACHE_PY" "$HOST_CACHE_DIR" "$BLOODKIT_DIR" "$METALLIB" "$0" \
    "$SDK" "$TARGET" "$ARCHIVE" "${HOST_FILES[@]}" <<'PYTHON'
import contextlib, io, os, re, runpy, shlex, sys
from pathlib import Path

helper, out, kit, shaders, script, sdk, target, archive = sys.argv[1:9]
sources = sys.argv[9:]
prepared = io.StringIO()
cache = runpy.run_path(helper, run_name="bk_host_cache")
flags = cache["host_flags"]("ios", kit, target, archive == "1")
print("HOST_COMPILE_FLAGS=(" + shlex.join(flags) + ")")
sys.argv = [helper, "prepare", "--platform", "ios", "--kit", kit, "--sdk", sdk, "--target", target, "--flags", shlex.join(flags)]
with contextlib.redirect_stdout(prepared):
    status = cache["main"]()
if status:
    sys.exit(status)
if not status:
    print(prepared.getvalue(), end="")
    named = re.search(r"(?m)^BK_HOST_SOURCES=(.*)$", prepared.getvalue())
    if named:
        sources = shlex.split(named[1])[0].split()
cached = []
for source in sources:
    obj = os.path.join(out, Path(source).stem + ".o")
    try:
        stamp = os.stat(obj).st_mtime_ns
        # Clang writes a single Make rule, with continued lines and escaped spaces.
        rule = Path(obj + ".d").read_text().replace("\\\n", " ").replace("$$", "$")
        words = shlex.shlex(rule, posix=True)
        words.whitespace_split = True
        words.quotes = words.commenters = ""
        target_name, *deps = words
        if target_name != obj + ":" or os.path.join(kit, source) not in deps:
            continue
        if all(os.stat(path).st_mtime_ns < stamp for path in [*deps, shaders, script]):
            cached.append(source)
    except (OSError, ValueError):
        pass  # Missing input or unreadable rule: let clang rebuild.
print("CACHED=" + shlex.quote("".join(name + " " for name in cached)))
PYTHON
)"
CACHED=""
BK_HOST_CACHE_AVAILABLE=0
eval "$HOST_PREP"
if [[ "$BK_HOST_CACHE_AVAILABLE" == "1" && -n "${BK_HOST_SOURCES:-}" ]]; then
    read -r -a HOST_FILES <<< "$BK_HOST_SOURCES"
    HOST_ARCHIVE="$BK_HOST_ARCHIVE"
fi

HOST_OBJS=()
HOST_PIDS=()
for f in "${HOST_FILES[@]}"; do
    name="$(basename "$f" .m)"
    obj="$HOST_CACHE_DIR/$name.o"
    HOST_OBJS+=("$obj")
    if [[ " $CACHED" == *" $f "* ]]; then continue; fi
    # A failed compile must not leave a new dependency list beside an old object.
    rm -f "$obj"
    xcrun -sdk "$SDK" clang \
        "${HOST_COMPILE_FLAGS[@]}" \
        -MMD -MF "$obj.d" \
        -c "$BLOODKIT_DIR/$f" \
        -o "$obj" &
    HOST_PIDS+=($!)
done
# Cache copies and real compiles alike run side by side.
HOST_FAILED=0
for pid in ${HOST_PIDS[@]+"${HOST_PIDS[@]}"}; do wait "$pid" || HOST_FAILED=1; done
if [[ "$HOST_FAILED" -ne 0 ]]; then exit 1; fi
# Keep the object paths beside the bundle for tools and tests that expect them.
for f in "${HOST_FILES[@]}"; do
    name="$(basename "$f" .m)"
    obj="$HOST_CACHE_DIR/$name.o"
    old="$OUT_DIR/$name.o"
    if [[ ! "$old" -ef "$obj" ]]; then
        rm -f "$old"
        if [[ -f "$obj" ]]; then ln "$obj" "$old" 2>/dev/null || cp "$obj" "$old"; fi
    fi
done

# Full LTO leaves Blood's code generation to the linker. Keep its object file, or the dSYM has no lines of Blood.
LTO_OBJ=()
# The linker generates it for a plain arm64, and stops at the AES and SHA instructions in Blood's TLS. Every iPhone and iPad
# that runs iOS 17.4 has them.
if [[ "$SMALL" -eq 1 ]]; then LTO_OBJ=(-Xlinker -mllvm -Xlinker -mattr=+crypto); fi
if [[ "$ARCHIVE" -eq 1 && "$SMALL" -eq 1 ]]; then LTO_OBJ+=(-Xlinker -object_path_lto -Xlinker "$OUT_DIR/lto.o"); fi

bk_profile "link"
echo "[4/6] Linking ${APP_NAME}.app ($TARGET)..."
HOST_LINK=("${HOST_OBJS[@]}")
if [[ -n "$HOST_ARCHIVE" && -f "$HOST_ARCHIVE" ]]; then
    HOST_LINK=()
fi
xcrun -sdk "$SDK" clang \
    -arch arm64 -target "$TARGET" \
    -fobjc-arc -O2 -Wl,-dead_strip ${LTO_OBJ[@]+"${LTO_OBJ[@]}"} \
    "$OUT_DIR/libapp.a" \
    ${HOST_LINK[@]+"${HOST_LINK[@]}"} \
    ${HOST_ARCHIVE:+"$HOST_ARCHIVE"} \
    -framework Network -framework UIKit \
    -framework Foundation \
    -framework Metal \
    -framework QuartzCore \
    -framework CoreText \
    -framework CoreGraphics \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework Security \
    -framework UserNotifications \
    -framework LocalAuthentication \
    -framework AVFoundation \
    -framework AVFAudio \
    -framework CoreVideo \
    -framework CoreMedia \
    -lsqlite3 \
    ${EXTRA_FRAMEWORKS[@]+"${EXTRA_FRAMEWORKS[@]}"} \
    -o "$BIN_PATH"

if [[ -z "$DEV" ]] && LC_ALL=C grep -aq "__bk_dev_build__" "$BIN_PATH"; then
    rm -rf "$APP_DIR"
    echo "error: this build has the dev loop's code in it. Build from the project itself, not from build/.dev." >&2
    exit 1
fi

if [[ "$ARCHIVE" -eq 1 ]]; then
    # While the object files are still there: the binary only points at their debug info.
    DSYM="$OUT_DIR/$EXECUTABLE.dSYM"
    rm -rf "$DSYM"
    xcrun dsymutil "$BIN_PATH" -o "$DSYM"
    xcrun strip -S -x "$BIN_PATH"
    BIN_UUID="$(xcrun dwarfdump --uuid "$BIN_PATH" | awk '{ print $2 }')"
    DSYM_UUID="$(xcrun dwarfdump --uuid "$DSYM" | awk '{ print $2 }')"
    if [[ -z "$BIN_UUID" || "$BIN_UUID" != "$DSYM_UUID" ]]; then
        echo "error: the dSYM (${DSYM_UUID:-no UUID}) does not match the app (${BIN_UUID:-no UUID})" >&2
        exit 1
    fi
fi

bk_profile "icon, Info.plist, assets"
if [[ "$KEEP_BUNDLE" -eq 0 ]]; then
echo "[5/6] Generating App Icon & Info.plist..."
ICON_PNG="$APP_DIR/AppIcon60x60@3x.png"
if [[ "$ARCHIVE" -eq 1 || "$LAYERED_ICON" -eq 1 ]]; then
    :  # From the asset catalogue, below
elif [[ -f "$ICON_PATH" && "$ICON_PATH" == *.png ]]; then
    sips -z 180 180 "$ICON_PATH" --out "$ICON_PNG" >/dev/null 2>&1 || cp "$ICON_PATH" "$ICON_PNG"
    sips -z 120 120 "$ICON_PATH" --out "$APP_DIR/AppIcon60x60@2x.png" >/dev/null 2>&1 || true
    sips -z 152 152 "$ICON_PATH" --out "$APP_DIR/AppIcon76x76@2x~ipad.png" >/dev/null 2>&1 || true
else
    # Every app gets the same placeholder, and drawing it in Python takes 170 ms: draw it once.
    ICON_CACHE="${BK_ICON_CACHE:-$HOME/Library/Caches/bloodkit/placeholder-icons}/$(cksum < "$0" | tr ' ' '-')"
    if [[ ! -d "$ICON_CACHE" ]]; then
    mkdir -p "$(dirname "$ICON_CACHE")"
    ICON_STAGE="$(mktemp -d "$(dirname "$ICON_CACHE")/.new.XXXXXX")"
    # Render a crisp crimson Liquid Glass BloodKit icon via CoreGraphics (zero external tools required!)
    python3 - "$ICON_STAGE" <<'PY'
import sys, os, math, struct, zlib

out_dir = sys.argv[1]

def write_png(path, w, h, rgba):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    raw = bytearray()
    stride = w * 4
    for y in range(h):
        raw.append(0)
        raw.extend(rgba[y*stride:(y+1)*stride])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)

def render_icon(sz):
    buf = bytearray(sz * sz * 4)
    inv = 1.0 / sz
    for y in range(sz):
        ny = y * inv
        for x in range(sz):
            nx = x * inv
            # Deep obsidian -> crimson radial aurora backdrop
            dx, dy = nx - 0.5, ny - 0.48
            d = math.hypot(dx, dy)
            r = 0.08 + 0.34 * max(0.0, 1.0 - d * 1.45) + 0.14 * (1.0 - ny)
            g = 0.04 + 0.05 * max(0.0, 1.0 - d * 1.5)
            b = 0.11 + 0.14 * max(0.0, 1.0 - math.hypot(nx - 0.72, ny - 0.25) * 1.6)

            # Teardrop / Liquid Glass droplet SDF centered at (0.5, 0.54)
            px = (nx - 0.5) * 2.4
            py = (ny - 0.56) * 2.4
            if py < 0.0:
                t = max(0.0, min(1.0, -py / 0.85))
                rad = 0.52 * ((1.0 - t) ** 1.15)
                drop = abs(px) - rad
                if py < -0.82:
                    drop = math.hypot(px, py + 0.82)
            else:
                drop = math.hypot(px, py) - 0.52

            if drop < 0.02:
                edge = max(0.0, min(1.0, (0.02 - drop) / 0.04))
                # Glossy ruby glass interior + specular top-left rim
                glow = max(0.0, 1.0 - math.hypot(px + 0.18, py + 0.12) * 1.2)
                rim = math.exp(-abs(drop) * 28.0) * (0.45 + 0.55 * max(0.0, -px * 0.6 - py * 0.8))
                dr = min(1.0, 0.84 + 0.16 * glow + rim * 0.7)
                dg = min(1.0, 0.10 + 0.24 * glow + rim * 0.65)
                db = min(1.0, 0.20 + 0.22 * glow + rim * 0.75)
                r = r * (1.0 - edge) + dr * edge
                g = g * (1.0 - edge) + dg * edge
                b = b * (1.0 - edge) + db * edge

            idx = (y * sz + x) * 4
            buf[idx]     = int(max(0, min(255, r * 255)))
            buf[idx + 1] = int(max(0, min(255, g * 255)))
            buf[idx + 2] = int(max(0, min(255, b * 255)))
            buf[idx + 3] = 255
    return buf

for name, sz in [("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180), ("AppIcon76x76@2x~ipad.png", 152)]:
    write_png(os.path.join(out_dir, name), sz, sz, render_icon(sz))
PY
    # A rename publishes all three at once, so a reader never sees a part of the set.
    mv "$ICON_STAGE" "$ICON_CACHE" 2>/dev/null || true
    rm -rf "$ICON_STAGE"
    fi
    cp "$ICON_CACHE"/*.png "$APP_DIR/"
fi

PLIST_NAME="$(bk_plist_text "$APP_NAME")"
PLIST_EXECUTABLE="$(bk_plist_text "$EXECUTABLE")"
PLIST_DISPLAY="$(bk_plist_text "$DISPLAY_NAME")"
cat > "$APP_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>${PLIST_EXECUTABLE}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>${PLIST_NAME}</string>
    <key>CFBundleDisplayName</key><string>${PLIST_DISPLAY}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>MinimumOSVersion</key><string>${MIN_IOS}</string>
    <key>ITSAppUsesNonExemptEncryption</key><${NON_EXEMPT}/>
    <key>UIRequiredDeviceCapabilities</key>
    <array><string>arm64</string></array>
    <key>CADisableMinimumFrameDurationOnPhone</key><true/>
    <key>NSFaceIDUsageDescription</key><string>Authenticate with Face ID in ${PLIST_DISPLAY}.</string>
    <key>CFBundleIcons</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key>
            <array>
                <string>AppIcon60x60</string>
            </array>
        </dict>
    </dict>
    <key>CFBundleIcons~ipad</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key>
            <array>
                <string>AppIcon60x60</string>
                <string>AppIcon76x76</string>
            </array>
        </dict>
    </dict>
    <key>UILaunchScreen</key><dict/>
    <key>UIDeviceFamily</key>
    <array><integer>1</integer><integer>2</integer></array>
    <key>UISupportedInterfaceOrientations</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
    <key>UISupportedInterfaceOrientations~ipad</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationPortraitUpsideDown</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneConfigurationName</key><string>Default Configuration</string>
                    <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
                </dict>
            </array>
        </dict>
    </dict>
</dict>
</plist>
EOF

if [[ "$BACKGROUND_AUDIO" -eq 1 ]]; then
    plutil -insert UIBackgroundModes -json '["audio"]' "$APP_DIR/Info.plist"
fi

if [[ "$MODE" == "device" ]]; then
    # What Xcode writes about itself into every device build. App Store Connect reads it.
    add_built_with() {
        if [[ -z "$2" ]]; then echo "error: could not read $1 from the active Xcode ($(xcode-select -p))" >&2; exit 1; fi
        plutil -insert "$1" -string "$2" "$APP_DIR/Info.plist"
    }
    PLATFORM_DIR="$(xcrun --sdk "$SDK" --show-sdk-platform-path)"
    SDK_VERSION="$(xcrun --sdk "$SDK" --show-sdk-version)"
    XCODE_VERSION="$(xcodebuild -version)"
    plutil -insert CFBundleSupportedPlatforms -json '["iPhoneOS"]' "$APP_DIR/Info.plist"
    # Xcode 27.2 is 2720, and 16.2.1 is 1621
    add_built_with DTXcode "$(awk '$1 == "Xcode" { split($2, v, "."); printf "%02d%d%d", v[1], v[2], v[3] }' <<< "$XCODE_VERSION")"
    add_built_with DTXcodeBuild "$(awk '/^Build version/ { print $3 }' <<< "$XCODE_VERSION")"
    add_built_with DTSDKName "${SDK}${SDK_VERSION}"
    add_built_with DTSDKBuild "$(xcrun --sdk "$SDK" --show-sdk-build-version)"
    add_built_with DTPlatformName "$(plutil -extract AdditionalInfo.DTPlatformName raw "$PLATFORM_DIR/Info.plist")"
    add_built_with DTPlatformVersion "$(plutil -extract AdditionalInfo.DTPlatformVersion raw "$PLATFORM_DIR/Info.plist")"
    add_built_with DTPlatformBuild "$(plutil -extract ProductBuildVersion raw "$PLATFORM_DIR/version.plist")"
    add_built_with DTCompiler "$(plutil -extract DefaultProperties.DEFAULT_COMPILER raw "$PLATFORM_DIR/Info.plist")"
    add_built_with BuildMachineOSBuild "$(sw_vers -buildVersion)"
fi
# Why BloodKit calls the APIs that Apple wants a reason for
if [[ -n "$PRIVACY_MANIFEST" ]]; then
    printf '%s\n' "$MERGED_PRIVACY" > "$APP_DIR/PrivacyInfo.xcprivacy"
elif [[ "$MODE" == "device" ]]; then
    cp "$HOST_PRIVACY" "$APP_DIR/"
fi

CATALOG_ICON=()
if [[ "$ICON_SET" -eq 1 && ( "$ARCHIVE" -eq 1 || "$LAYERED_ICON" -eq 1 ) ]]; then
    plutil -remove CFBundleIcons "$APP_DIR/Info.plist"
    plutil -remove CFBundleIcons~ipad "$APP_DIR/Info.plist"
    CATALOG_ICON=("$ICON_PATH")
fi
# Skip actool when there is neither an accent colour nor a configured icon for the catalogue.
if [[ -n "$ACCENT" || "${#CATALOG_ICON[@]}" -gt 0 ]]; then
    "$ROOT/scripts/accent-color.sh" "$ACCENT" "$SDK" "$MIN_IOS" "$APP_DIR" "$APP_DIR/Info.plist" ${CATALOG_ICON[@]+"${CATALOG_ICON[@]}"}
fi

# documents, ios.files_app and ios.info_plist from bk.json
if [[ -n "$APP_PKG_DIR" && -f "$BK_WORKSPACE/bk.json" ]]; then
    adapter=("$ROOT/scripts/bk_app.py")
    if [[ -f "$ROOT/scripts/bk_ship.py" ]]; then adapter=("$ROOT/scripts/bk_ship.py" _app); fi
    /usr/bin/python3 -I -B "${adapter[@]}" plist "$BK_WORKSPACE" ios "$PKG_ABS" "$APP_DIR/Info.plist"
fi
plutil -lint -s "$APP_DIR/Info.plist"
if [[ -n "$DEV" ]]; then echo "$MADE_NOW" > "$MADE_WITH"; fi
fi

for ((i = 0; i < ${#RESOURCE_NAMES[@]}; i++)); do
    to="$APP_DIR/${RESOURCE_NAMES[i]}"
    # Only a bundle that the dev loop kept has it already
    if [[ "$KEEP_BUNDLE" -eq 1 ]]; then
        rm -rf "$to"
    elif [[ -e "$to" || -L "$to" ]]; then
        echo "error: the build made a '${RESOURCE_NAMES[i]}' of its own. Give the resource another name" >&2; exit 1
    fi
    # What links point to, as nothing they point to is on the phone
    cp -RL "${RESOURCE_FROM[i]}" "$to"
done

bk_profile "sign"
echo "[6/6] Signing $APP_DIR..."
SIGN=(--force --sign "${CODESIGN_IDENTITY:--}")
# An archive is made offline. The App Store signs again and needs no timestamp.
if [[ "$ARCHIVE" -eq 1 ]]; then SIGN+=(--timestamp=none); fi
if [[ -n "$ENTITLEMENTS" ]]; then
    # codesign takes only XML, and no comments in it
    plutil -convert xml1 -o "$OUT_DIR/entitlements.plist" "$ENTITLEMENTS"
    SIGN+=(--entitlements "$OUT_DIR/entitlements.plist")
fi
codesign "${SIGN[@]}" "$APP_DIR"
codesign --verify --strict "$APP_DIR"
if [[ "$ARCHIVE" -eq 1 && "$(xcrun dwarfdump --uuid "$BIN_PATH" | awk '{ print $2 }')" != "$DSYM_UUID" ]]; then
    echo "error: the program in the signed app is not the one that was built" >&2
    exit 1
fi

echo "Built $MODE bundle: $APP_DIR ($(du -sh "$BIN_PATH" | awk '{print $1}') binary)"
file "$BIN_PATH"
bk_profile_report

if [[ "$DO_RUN" -eq 1 && "$MODE" == "sim" ]]; then
    UDID="$(/usr/bin/python3 -B - "$ROOT/scripts" "$UDID" <<'PYTHON'
import sys
sys.path.insert(0, sys.argv[1])
import dev_loop

try:
    device, _ = dev_loop.choose_ios_simulator(sys.argv[2], allow_boot=True)
except dev_loop.Stop as error:
    sys.exit(str(error))
print(device["udid"])
PYTHON
)"
    # Boot if necessary and wait until the chosen device can install the app.
    /usr/bin/python3 -B - "$UDID" <<'PY'
import os, subprocess, sys
try:
    subprocess.run(["xcrun", "simctl", "bootstatus", sys.argv[1], "-b"], check=True,
                   timeout=float(os.getenv("BK_SIM_BOOT_TIMEOUT", "90")))
except subprocess.TimeoutExpired:
    print("bk: simulator boot timed out. Check bk doctor or increase BK_SIM_BOOT_TIMEOUT.", file=sys.stderr)
    sys.exit(124)
PY
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$UDID" "$APP_DIR"
    xcrun simctl launch "$UDID" "$BUNDLE_ID"
fi
