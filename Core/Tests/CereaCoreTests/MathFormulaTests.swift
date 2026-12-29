import XCTest
@testable import CereaCore

/// Formulas as answers commonly write them: each must be drawn, not shown as source.
final class MathFormulaTests: XCTestCase {
    private let formulas: [String] = [
        #"E = mc^2"#,
        #"\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}"#,
        #"\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}"#,
        #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
        #"\lim_{x \to 0} \frac{\sin x}{x} = 1"#,
        #"f'(x) = \lim_{h \to 0} \frac{f(x+h) - f(x)}{h}"#,
        #"\nabla \cdot \mathbf{E} = \frac{\rho}{\varepsilon_0}"#,
        #"\nabla \times \mathbf{B} = \mu_0 \mathbf{J} + \mu_0 \varepsilon_0 \frac{\partial \mathbf{E}}{\partial t}"#,
        #"i\hbar \frac{\partial}{\partial t}\Psi(\mathbf{r},t) = \hat{H}\Psi(\mathbf{r},t)"#,
        #"P(A \mid B) = \frac{P(B \mid A)\, P(A)}{P(B)}"#,
        #"\binom{n}{k} = \frac{n!}{k!(n-k)!}"#,
        #"(x+y)^n = \sum_{k=0}^{n} \binom{n}{k} x^{n-k} y^k"#,
        #"\prod_{i=1}^{n} i = n!"#,
        #"A = \begin{pmatrix} a_{11} & a_{12} \\ a_{21} & a_{22} \end{pmatrix}"#,
        #"\begin{bmatrix} 1 & 0 & 0 \\ 0 & 1 & 0 \\ 0 & 0 & 1 \end{bmatrix}"#,
        #"\det\begin{vmatrix} a & b \\ c & d \end{vmatrix} = ad - bc"#,
        #"\left\| x \right\| = \sqrt{\sum_i x_i^2}"#,
        #"\begin{Vmatrix} x \end{Vmatrix} + \begin{Bmatrix} y \end{Bmatrix} + \begin{smallmatrix} a & b \end{smallmatrix}"#,
        #"\begin{pmatrix} a & \cdots & b \\ \vdots & \ddots & \vdots \\ c & \cdots & d \end{pmatrix}"#,
        #"|x| = \begin{cases} x & \text{if } x \ge 0 \\ -x & \text{otherwise} \end{cases}"#,
        #"f(x) = \begin{dcases} 0 & \text{if $x < 0$} \\ 1 & \text{if $x \geq 0$} \end{dcases}"#,
        #"\begin{aligned} (a+b)^2 &= (a+b)(a+b) \\ &= a^2 + 2ab + b^2 \end{aligned}"#,
        #"\begin{align*} x &= 1 \\ y &= 2 \end{align*}"#,
        #"\begin{align} \nabla f &= 0 \tag{1} \\ g &= 1 \label{two} \end{align}"#,
        #"\begin{gathered} a = b \\ c = d \end{gathered}"#,
        #"\begin{split} S &= a + b \\ &\quad + c \end{split}"#,
        #"\begin{alignedat}{2} x &= 1 & y &= 2 \end{alignedat}"#,
        #"\left[\begin{array}{cc|c} 1 & 2 & 3 \\ \hline 4 & 5 & 6 \end{array}\right]"#,
        #"\begin{array}{c|c} x & y \\ \hline 1 & 2 \\ \hline \end{array}"#,
        #"\mathbb{E}[X] = \int_{\Omega} X \, d\mathbb{P}"#,
        #"x \in \mathbb{R}^n, \quad n \in \mathbb{N}, \quad z \in \mathbb{C}"#,
        #"\mathcal{L}(\theta) = -\frac{1}{N}\sum_{i=1}^{N} \log p_\theta(y_i \mid x_i)"#,
        #"\mathfrak{g} = \mathrm{Lie}(G), \quad \mathscr{F}, \quad \mathbb{1}_{A}, \quad \mathbb{k}"#,
        #"\mathrm{softmax}(z)_i = \frac{e^{z_i}}{\sum_{j=1}^{K} e^{z_j}}"#,
        #"\mathrm{Attention}(Q,K,V) = \mathrm{softmax}\!\left(\frac{QK^\top}{\sqrt{d_k}}\right)V"#,
        #"\mathrm{d}S = \frac{\delta Q_{\mathrm{rev}}}{T}"#,
        #"\hat{y} = \vec{w} \cdot \vec{x} + \bar{b}"#,
        #"\overline{z_1 z_2} = \overline{z_1}\,\overline{z_2}"#,
        #"\widehat{ABC} + \widetilde{xy} + \dot{x} + \ddot{x} + \acute{a} + \grave{a} + \breve{a} + \check{a} + \mathring{A}"#,
        #"\overrightarrow{AB} + \overleftarrow{CD} + \underline{x}"#,
        #"\underbrace{a + \cdots + a}_{n \text{ times}} = na"#,
        #"\overbrace{1 + 2 + \dots + n}^{\text{sum}} = \frac{n(n+1)}{2}"#,
        #"\operatorname*{arg\,max}_{\theta} \; \mathcal{L}(\theta)"#,
        #"\arg\min_{w} \|Xw - y\|_2^2 + \lambda \lVert w \rVert_1"#,
        #"\max_{x \in S} f(x) \leq \sup_{x} f(x)"#,
        #"\limsup_{n\to\infty} a_n, \quad \liminf_{n\to\infty} a_n"#,
        #"\int\limits_0^1 x^2 \, dx, \quad \iint_D f, \quad \iiint_V g, \quad \oint_C \mathbf{F}\cdot d\mathbf{r}"#,
        #"\bigcup_{i=1}^n A_i \setminus \bigcap_{j} B_j \oplus \bigoplus_k V_k \otimes \bigotimes_l W_l"#,
        #"a \equiv b \pmod{n}, \quad a \bmod n, \quad \pod{m}"#,
        #"\color{red}{x} + \color{blue} y"#,
        #"\textcolor{#ff8800}{\frac{a}{b}} = \colorbox{yellow}{c}"#,
        #"\boxed{F = ma}"#,
        #"\cancel{x} + \phantom{yy} + \bcancel{z}"#,
        #"X_n \xrightarrow{d} \mathcal{N}(0, \sigma^2), \quad A \xleftarrow[k_2]{k_1} B"#,
        #"\overset{!}{=} \; \underset{x}{\mathrm{min}} \; \stackrel{\text{def}}{=}"#,
        #"\sum_{\substack{i < j \\ i, j \in S}} a_{ij}"#,
        #"\left\{ x \,\middle|\, x > 0 \right\}"#,
        #"\left\langle u, v \right\rangle \le \left\lvert u \right\rvert \cdot \left\lfloor v \right\rfloor"#,
        #"\Big( \sum_k a_k \Big)^2 \biggl[ b \biggr]"#,
        #"\forall \epsilon > 0 \; \exists \delta > 0 : |x - a| < \delta \implies |f(x) - L| < \epsilon"#,
        #"p \land q \lor \neg r \iff s \therefore t \because u"#,
        #"A \subseteq B \subsetneq C, \; x \notin \emptyset, \; a \leqslant b \gtrsim c \asymp d"#,
        #"f : X \hookrightarrow Y, \quad x \longmapsto x^2, \quad g \colon A \to B"#,
        #"\sqrt[3]{x^3 + y^3} \approx 1{,}000{,}000"#,
        #"\cfrac{1}{1 + \cfrac{1}{1 + x}}"#,
        #"e^{i\pi} + 1 = 0"#,
        #"H(X) = -\sum_{x \in \mathcal{X}} p(x) \log_2 p(x)"#,
        #"\sigma(x) = \frac{1}{1+e^{-x}} \hspace{2em} \text{(sigmoid)}"#,
        #"\mathbf{x}^{\mathsf{T}} \boldsymbol{\Sigma}^{-1} \mathbf{x}"#,
        ##"90^\circ, \; 5\%, \; \$3, \; \#1"##,
        #"\ce{CH4 + 2O2 -> CO2 + 2H2O}"#,
        #"\displaystyle\sum_{k} k \;\; \textstyle \prod_k k \notag"#,
        #"\mathop{\mathrm{Res}}_{z=0} f(z) \not\equiv 0"#,
    ]

    func testAllOfThemAreRead() {
        XCTAssertGreaterThanOrEqual(formulas.count, 60)
        for source in formulas { XCTAssertNotNil(MathParser.parse(source), source) }
    }

    func testBracesTakeTheirLabelsUnderAndOver() {
        guard case .scripts(let base, let sub, _, let limits)? = MathParser.parse(#"\underbrace{x}_{n}"#) else { return XCTFail() }
        XCTAssertEqual(base, .accent(MathMark.underbrace, .atom("x", .variable), under: true))
        XCTAssertNotNil(sub)
        XCTAssertTrue(limits)
    }

    func testColoursReachTheRunsOfALine() {
        let runs = MathParser.parse(#"a \textcolor{red}{b} c"#).flatMap(MathText.runs)
        XCTAssertEqual(runs?.map(\.color), [nil, "red", nil])
        XCTAssertEqual(runs?.map(\.text), ["a", "b", "c"])
        // `\color` goes on to the end of its group, and not past it.
        let switched = MathParser.parse(#"{\color{blue} b c} d"#).flatMap(MathText.runs)
        XCTAssertEqual(switched?.map(\.color), ["blue", nil])
    }

    func testRulesStandAloneInTheirRows() {
        guard case .grid(let rows, _, _, _)? = MathParser.parse(#"\begin{array}{c} a \\ \hline b \end{array}"#) else { return XCTFail() }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[1], [.rule])
        XCTAssertNil(MathParser.parse(#"a \hline"#))
    }

    func testAlphabets() {
        XCTAssertEqual(MathParser.parse(#"\mathbb{R}"#), .atom("ℝ", .upright))
        XCTAssertEqual(MathParser.parse(#"\mathfrak{g}"#), .atom("𝔤", .upright))
        XCTAssertEqual(MathParser.parse(#"\mathcal{L}"#), .atom("ℒ", .upright))
    }

    func testLaterAdditionsAreBoundedToo() {
        XCTAssertNil(MathParser.parse(String(repeating: #"\text{$"#, count: 300)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\xrightarrow["#, count: 200)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\overset"#, count: 500)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\hline "#, count: 100)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\substack{"#, count: 200)))
        XCTAssertNotNil(MathParser.parse(String(repeating: #"\color{red} x "#, count: 100)))
    }
}
