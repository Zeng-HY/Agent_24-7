"""Formulas in the web page: which text is taken as one, and which stays as typed.

node loads the real static/markdown-ui.js with markdown-it and returns what `extractMarkdownMath` finds.
A formula is (TeX, shown on its own line). A row with no formula must come back unchanged. A fourth value
is the exact text handed on to markdown-it, where a formula is a TPMATHSLOT mark and `\\$` is `&#36;`.
The page tests load the same file in a browser, to see where a formula lands and what is left alone.
"""
from __future__ import annotations

import json
import shutil
import subprocess
import unittest
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
NODE = shutil.which("node")

RUNNER = r"""
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const root = process.argv[1];
const window = {markdownit: require(path.join(root, 'static', 'markdown-it.min.js'))};
const document = {addEventListener() {}};
vm.runInNewContext(fs.readFileSync(path.join(root, 'static', 'markdown-ui.js'), 'utf8'), {window, document});
const found = JSON.parse(fs.readFileSync(0, 'utf8')).map(source => {
  const result = window.extractMarkdownMath(source);
  return {text: result.text, formulas: result.slots.map(slot => [slot.tex, !!slot.display, String(slot.raw)])};
});
process.stdout.write(JSON.stringify(found));
"""

CASES = [
    # A: The texts the 12-11 review found broken, and the price that must stay a price.
    ("A1", "Use $$ for the shell PID.\n\n```sh\necho $$\n```\n\nDone.", []),
    ("A2", "See \\[1\\] and \\[TODO\\] item.", []),
    ("A3", "Call foo\\(bar\\) twice.", []),
    ("A4", "Use $HOME/bin:$PATH please.", []),
    ("A5", "From $5 to $10.", []),
    # B: Formulas that must be found.
    ("B1", "The result is\n$$\nE = mc^2\n$$\ndone", [("E = mc^2", True)], "The result is\n\n\nTPMATHSLOT0END\n\n\ndone"),
    ("B2", "$$\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}$$", [("\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}", True)]),
    ("B3", "所以 $$E=mc^2$$ 成立。", [("E=mc^2", True)], "所以 \n\nTPMATHSLOT0END\n\n 成立。"),
    ("B4", "\\[ E = mc^2 \\]", [("E = mc^2", True)]),
    ("B5", "Then:\n\\[\n\\frac{a}{b} = c\n\\]\nwhere c is given.", [("\\frac{a}{b} = c", True)]),
    ("B6", "Inline \\(x^2\\) works.", [("x^2", False)]),
    ("B7", "We have $E=mc^2$ here.", [("E=mc^2", False)]),
    ("B8", "$$\n\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}\n$$", [("\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", True)]),
    ("B9", "> 设\n> \\[\n> E = mc^2\n> \\]\n> 其中 $m$ 是质量。", [("E = mc^2", True), ("m", False)], "> 设\n> TPMATHSLOT0END\n> 其中 TPMATHSLOT1END 是质量。"),
    ("B10", "1. First:\n   $$E=mc^2$$\n   then more\n2. Second", [("E=mc^2", True)], "1. First:\n   TPMATHSLOT0END\n   then more\n2. Second"),
    ("B11", "- \\[ a^2 + b^2 = c^2 \\]", [("a^2 + b^2 = c^2", True)], "- TPMATHSLOT0END"),
    ("B12", "Let $x$ and $y$ be reals, and $n$ too.", [("x", False), ("y", False), ("n", False)]),
    ("B13", "设$x$为实数，且$x_1 \\le x_2$。", [("x", False), ("x_1 \\le x_2", False)]),
    ("B14", "where \\(\\alpha\\) and \\(x_i\\) are given, \\(n\\) too.", [("\\alpha", False), ("x_i", False), ("n", False)]),
    ("B15", "If the price is $5, then $x=5$ holds.", [("x=5", False)]),
    ("B16", "Costs \\$5 and $a+b$.", [("a+b", False)], "Costs &#36;5 and TPMATHSLOT0END."),
    ("B17", "| a | b |\n|---|---|\n| $x^2$ | $y$ |", [("x^2", False), ("y", False)]),
    ("B18", "$$\na = b \\\\\nc = d\n$$", [("a = b \\\\\nc = d", True)]),
    ("B19", "Sum: $\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}$.", [("\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}", False)]),
    ("B20", "> $$E=mc^2$$", [("E=mc^2", True)], "> TPMATHSLOT0END"),
    ("B21", "The set $\\{1, 2\\}$ and $|x|$.", [("\\{1, 2\\}", False), ("|x|", False)]),
    ("B22", "Run `echo $a $b` now and $x$.", [("x", False)]),
    ("B23", "```sh\necho $a $b\n```\nand $x$", [("x", False)]),
    ("B24", "Primes: $x'$ and $x_1'$.", [("x'", False), ("x_1'", False)]),
    ("B25", "| a | b |\n|---|---|\n| $$x^2$$ | 1 |", [("x^2", True)], "| a | b |\n|---|---|\n| TPMATHSLOT0END | 1 |"),
    ("B26", "1. Solve:\n   $$\n   x = 1\n   $$\n   done", [("x = 1", True)], "1. Solve:\n   TPMATHSLOT0END\n   done"),
    ("B27", "当 $a \\neq 0$ 时，方程 $ax^2+bx+c=0$ 的解为：\n\n$$x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}$$", [("a \\neq 0", False), ("ax^2+bx+c=0", False), ("x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}", True)]),
    ("B28", "The $x$-axis, ($y$), \"$z$\" and $-1$.", [("x", False), ("y", False), ("z", False), ("-1", False)]),
    ("B29", "共有 $3$ 种，分别取 \\(1\\)、\\(2\\)。", [("3", False), ("1", False), ("2", False)]),
    ("B30", "The probability $P(A)$ is small.", [("P(A)", False)]),
    ("B31", "on the interval $(a,b)$ here", [("(a,b)", False)]),
    ("B32", "There are $n!$ orders.", [("n!", False)]),
    ("B33", "The ratio $a/b$ is fixed.", [("a/b", False)]),
    ("B34", "$$f(x)$$", [("f(x)", True)]),
    ("B35", "Let $g(x, y)$ be smooth.", [("g(x, y)", False)]),
    # C: Money is not a formula.
    ("C1", "It costs $100 today.", []),
    ("C2", "Between $5 and $10 per month.", []),
    ("C3", "Costs $5-$10.", []),
    ("C4", "Either $5/$10.", []),
    ("C5", "Pay $5 now and get $ back, or $5.00 and $6.50.", []),
    ("C6", "Revenue grew from $5k to $10k.", []),
    ("C7", "Budget ($5M) vs ($10M).", []),
    ("C8", "价格从$5涨到$10。", []),
    ("C9", "花了$5，又花了$10，一共$15。", []),
    ("C10", "US$5 and US$10", []),
    ("C11", "plan A ($20/mo) or plan B ($200/yr)", []),
    ("C12", "It is $20+ per seat and $30+ for pro.", []),
    ("C13", "Fee: $1.50 (3%) or $2 (5%).", []),
    ("C14", "Costs \\$5 and \\$10.", [], "Costs &#36;5 and &#36;10."),
    ("C16", "$TSLA$ and $BABA$ rose today.", []),
    # D: Shell, code and escaped brackets written in running text are not formulas.
    ("D1", "Set $HOME and $PATH first.", []),
    ("D2", "compute $a+$b in bash", []),
    ("D3", "Call $('#a').text($('#b').val()) to copy.", []),
    ("D4", "Open https://x.test/api?$filter=a&$select=b now", []),
    ("D5", "Use the regex ^a$ or ^b$ to match.", []),
    ("D6", "Write ${a} and ${b} in JS.", []),
    ("D7", "Use $(CC) and $(CFLAGS).", []),
    ("D8", "my $x = $y + 1;", []),
    ("D9", "echo $name . $title;", []),
    ("D10", "the file is ${name}_${date}.log", []),
    ("D11", "run $(date +%F)_$(hostname) there", []),
    ("D12", "Call $('#item-1').append($('<div>')) to add.", []),
    ("D13", "for($i=0;$i<10;$i++) and $arr[0]=$b", []),
    ("D14", "INSERT ... VALUES($1,$2,$3) WHERE id = $1 AND name = $2", []),
    ("D15", "awk prints $1$2 and $NF, kill $$ ends it", []),
    ("D16", "Use $env:PATH and $env:HOME in PowerShell, then \"$($x.Name)$($y)\".", []),
    ("D17", "Check $? and $# and $@ after it.", []),
    ("D18", "$(OBJDIR)/$(TARGET): $(SRC)", []),
    ("D19", "A \\(note\\) here and \\(TM\\) there.", []),
    ("D21", "\\[1\\] Smith et al., 2020.", []),
    ("D22", "a path like C:\\[tmp\\] and arr\\[0\\] too", []),
    ("D23", "In CI use ${{ a }}-${{ b }} or ${var.a}-${var.b}.", []),
    ("D24", "In Excel use $A$1:$B$2 or =$A1+$B1.", []),
    ("D25", "Write $...$ for inline and $$...$$ for display.", []),
    ("D26", "$primary-color: $blue; and $scope.x = $rootScope.y", []),
    ("D27", "Build into $(OBJ)/$@ from $(SRC)/$< here.", []),
    ("D28", "Use $$ (or so) $$ here", []),
    # E: Nothing inside code is looked at.
    ("E1", "Type `\\$5` literally and `$x$` too.", []),
    ("E2", "> ```sh\n> echo $$\n> kill $$\n> ```\n", []),
    ("E3", "1. item\n\n    ```sh\n    echo $$\n    kill $$\n    ```\n", []),
    ("E4", "intro\n```py\nprint(\"$a$\")\n", []),
    ("E5", "~~~\n$$\nx\n$$\n~~~\nafter", []),
    ("E6", "Use $$ for the PID, e.g. `echo $$` prints it.", []),
    ("E7", "- step:\n  ```sh\n  echo $a$b $$ $$\n  ```\n- next $x$", [("x", False)]),
    # F: Half-written or misplaced marks stay as typed.
    ("F1", "The result is\n$$\nE = mc^2", []),
    ("F2", "Let $x = 5 be", []),
    ("F3", "A $$ here.\n\nAnd $$ there.", []),
    ("F4", "$$\n\nE = mc^2\n$$", []),
    ("F5", "text \\[ x^2 \\] more text", []),
    ("F6", "\\[ x^2 \\] trailing words", []),
    ("F7", "cost is $ 5 and $ 6", []),
    ("F8", "a $x $ b", []),
    ("F9", "Empty $$$$ and $$ $$ stay.", []),
    ("F10", "\\(a\nb\\)", []),
    ("F11", "The value $f(x$ is odd.", []),
    # G: Known results of the rules: f(x) is a formula, AB and $n$th are not, bare numbers are formulas.
    ("G1", "The function $f(x)$ is continuous.", [("f(x)", False)]),
    ("G2", "It runs in $O(n)$ time.", [("O(n)", False)]),
    ("G3", "where \\(f(x)\\) is given", [("f(x)", False)]),
    ("G4", "Segment $AB$ and point $P$.", [("P", False)]),
    ("G5", "the $n$th term", []),
    ("G6", "\\[\nx^2\n\\].", []),
    ("G7", "The price is $5$ and up.", [("5", False)]),
    ("G8", "Steps \\(1\\) and \\(2\\) are done.", [("1", False), ("2", False)]),
]


@unittest.skipUnless(NODE, "node is not installed")
class MarkdownMath(unittest.TestCase):
    def test_which_text_is_a_formula(self):
        run = subprocess.run([NODE, "-e", RUNNER, str(ROOT)], input=json.dumps([case[1] for case in CASES]),
                             capture_output=True, encoding="utf-8")
        self.assertEqual(run.returncode, 0, run.stderr)
        found = json.loads(run.stdout)
        self.assertEqual(len(found), len(CASES))
        self.assertGreaterEqual(len(CASES), 24)
        for case, got in zip(CASES, found):
            name, source, formulas = case[:3]
            with self.subTest(case=name):
                self.assertEqual([(tex, display) for tex, display, _raw in got["formulas"]], formulas)
                for _tex, _display, raw in got["formulas"]:
                    self.assertIn(raw, source)
                if len(case) > 3:
                    self.assertEqual(got["text"], case[3])
                elif not formulas:
                    self.assertEqual(got["text"], source)


LOOK = """(text) => {
  const box = document.createElement('div');
  box.innerHTML = window.renderMarkdown(text);
  const count = selector => box.querySelectorAll(selector).length;
  return {
    marks: box.innerHTML.includes('TPMATHSLOT'),
    inline: count('.tp-math-inline'), own_line: count('.tp-math-block'), drawn: count('.katex'),
    as_code: [...box.querySelectorAll('.tp-math-inline > code, .tp-math-block > code')].map(n => n.textContent),
    paragraph: count('div.tp-math-block'), empty: [...box.querySelectorAll('p')].filter(n => !n.textContent.trim()).length,
    items: count('li'), in_items: count('li .tp-math-block'),
    quotes: count('blockquote'), in_quotes: count('blockquote .tp-math-block, blockquote .tp-math-inline'),
    cells: [...box.querySelectorAll('td')].map(n => n.querySelectorAll('.tp-math-block').length),
    code: [...box.querySelectorAll('pre')].map(n => n.textContent),
    links: [...box.querySelectorAll('a')].map(n => n.getAttribute('href')),
    unsafe: count('script, [onerror], a[href^="javascript"]'),
  };
}"""


class MarkdownMathPage(unittest.TestCase):
    def looks(self, pw, engine, texts, katex=True):
        static = ROOT / "static"
        names = ["markdown-it.min.js", "purify.min.js"] + (["katex/katex.min.js"] if katex else []) + ["markdown-ui.js"]
        browser = pw.webkit.launch() if engine == "webkit" else pw.chromium.launch(channel="chrome", headless=True)
        try:
            page = browser.new_page(viewport={"width": 390, "height": 844})
            errors: list[str] = []
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.set_content("<!doctype html><meta charset='utf-8'><body></body>")
            for name in names:
                page.add_script_tag(path=str(static / name))
            seen = [page.evaluate(LOOK, text) for text in texts]
        finally:
            browser.close()
        self.assertEqual(errors, [])
        for got in seen:
            self.assertFalse(got["marks"], got)
            self.assertEqual(got["unsafe"], 0, got)
        return seen

    def test_lists_quotes_tables_and_code_stay_whole(self):
        texts = [
            "1. First:\n   $$E=mc^2$$\n   then more\n2. Second",
            "> 设\n> \\[\n> E = mc^2\n> \\]\n> 其中 $m$ 是质量。",
            "| a | b |\n|---|---|\n| $$x^2$$ | 1 |",
            "The result is\n$$\nE = mc^2\n$$\ndone",
            "Use $$ for the shell PID.\n\n```sh\necho $$\n```\n\nDone.",
            "Text\n\n    x = $a^2$ and $$b^2$$\n\nafter",
            "[a](https://x.test/?q=$a^2$) and $\\href{javascript:alert(1)}{x}$",
        ]
        with sync_playwright() as pw:
            for engine in ("webkit", "chromium"):
                with self.subTest(engine=engine):
                    in_list, in_quote, in_table, alone, shell, indented, link = self.looks(pw, engine, texts)
                    self.assertEqual((in_list["items"], in_list["in_items"], in_list["drawn"]), (2, 1, 1))
                    self.assertEqual((in_quote["quotes"], in_quote["in_quotes"], in_quote["drawn"]), (1, 2, 2))
                    self.assertEqual((in_table["cells"], in_table["drawn"]), ([1, 0], 1))
                    self.assertEqual((alone["paragraph"], alone["empty"], alone["drawn"]), (1, 0, 1))
                    self.assertEqual((shell["own_line"], shell["inline"], shell["code"]), (0, 0, ["echo $$\n"]))
                    self.assertEqual((indented["own_line"], indented["inline"], indented["code"]),
                                     (0, 0, ["x = $a^2$ and $$b^2$$\n"]))
                    self.assertEqual((link["links"], link["inline"]), (["https://x.test/?q=$a^2$"], 1))

    def test_without_katex_the_formula_is_shown_as_code(self):
        with sync_playwright() as pw:
            for engine in ("webkit", "chromium"):
                with self.subTest(engine=engine):
                    inline, own_line = self.looks(pw, engine, ["We have $E=mc^2$ here.", "$$\nx = 1\n$$"], katex=False)
                    self.assertEqual((inline["as_code"], inline["drawn"]), (["E=mc^2"], 0))
                    self.assertEqual((own_line["as_code"], own_line["paragraph"]), (["x = 1"], 1))


if __name__ == "__main__":
    unittest.main()
