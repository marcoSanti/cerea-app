// Generated from Cerea's src/lib/utils/slides/{neutral,cerea-theme,slides}.css, comments removed:
// a deck looks here as it does in the web interface.

enum SlideSheets {
    static let neutral = #"""
    :root {
    	--cerea-accent: var(--brand-accent, #7008e7);
    	--cerea-muted: #6b7280;
    	--cerea-surface: rgba(127, 127, 127, 0.14);
    }
    body {
    	background: #fff;
    	font-family: var(--brand-font, system-ui, sans-serif);
    	font-size: 32px;
    	line-height: 1.35;
    }
    :where(.reveal) {
    	color: #111827;
    }
    :where(.reveal .slides section) {
    	text-align: left;
    }
    :where(.reveal) :where(h1, h2, h3, h4, h5, h6) {
    	margin: 0;
    	font-family: inherit;
    	font-weight: 700;
    	line-height: 1.15;
    	letter-spacing: normal;
    	text-transform: none;
    	text-shadow: none;
    }
    :where(.reveal) :where(h1) {
    	font-size: 2em;
    }
    :where(.reveal) :where(h2) {
    	font-size: 1.6em;
    }
    :where(.reveal) :where(h3) {
    	font-size: 1.25em;
    }
    :where(.reveal) :where(p, ul, ol, dl, dd, blockquote, pre, figure) {
    	margin: 0;
    }
    :where(.reveal) :where(ul, ol) {
    	padding-left: 1.2em;
    }
    :where(.reveal) :where(ul) {
    	list-style: disc;
    }
    :where(.reveal) :where(ol) {
    	list-style: decimal;
    }
    :where(.reveal) :where(table) {
    	border-collapse: collapse;
    }
    :where(.reveal) :where(th, td) {
    	text-align: left;
    	padding: 0.25em 0.6em;
    }
    :where(.reveal) :where(img, video, svg) {
    	max-width: 100%;
    }
    :where(.reveal) :where(a) {
    	color: var(--brand-accent, #7008e7);
    }
    :where(.reveal) :where(code, pre) {
    	font-family: ui-monospace, "SF Mono", "Cascadia Mono", "DejaVu Sans Mono", Consolas, monospace;
    }
    """#
    static let cerea = #"""
    .reveal {
    	font-family: var(--r-main-font);
    	font-size: 38px;
    	font-weight: 400;
    	color: var(--r-main-color);
    }
    .reveal .slides {
    	text-align: left;
    }
    .reveal .slides section {
    	line-height: 1.35;
    }
    .reveal h1,
    .reveal h2,
    .reveal h3,
    .reveal h4 {
    	margin: 0 0 0.45em;
    	font-family: var(--r-heading-font);
    	color: var(--r-heading-color);
    	font-weight: 650;
    	line-height: 1.15;
    	letter-spacing: -0.01em;
    	text-transform: none;
    	text-shadow: none;
    }
    .reveal h1 {
    	font-size: 2.1em;
    }
    .reveal h2 {
    	font-size: 1.6em;
    }
    .reveal h3 {
    	font-size: 1.2em;
    }
    .reveal h4 {
    	font-size: 1em;
    }
    .reveal p {
    	margin: 0 0 0.7em;
    }
    .reveal ul,
    .reveal ol {
    	display: block;
    	margin: 0 0 0.7em 1.1em;
    	padding: 0;
    }
    .reveal li {
    	margin: 0.28em 0;
    }
    .reveal li::marker {
    	color: var(--cerea-accent);
    }
    .reveal a {
    	color: var(--r-link-color);
    	text-decoration: underline;
    	text-underline-offset: 0.15em;
    }
    .reveal strong {
    	font-weight: 650;
    	color: var(--r-heading-color);
    }
    .reveal small {
    	color: var(--cerea-muted);
    	font-size: 0.65em;
    }
    .reveal hr {
    	border: 0;
    	border-top: 2px solid var(--cerea-surface);
    	margin: 0.8em 0;
    }
    .reveal img {
    	max-width: 100%;
    	max-height: 60vh;
    	margin: 0.3em 0;
    	border: 0;
    	background: none;
    	box-shadow: none;
    	border-radius: 10px;
    }
    .reveal blockquote {
    	display: block;
    	width: auto;
    	margin: 0.6em 0;
    	padding: 0.4em 0.9em;
    	background: var(--cerea-surface);
    	border-left: 6px solid var(--cerea-accent);
    	border-radius: 6px;
    	box-shadow: none;
    	font-style: normal;
    }
    .reveal blockquote p {
    	margin: 0.2em 0;
    }
    .reveal code {
    	font-family: var(--r-code-font);
    	font-size: 0.85em;
    	background: var(--cerea-surface);
    	padding: 0.05em 0.3em;
    	border-radius: 4px;
    }
    .reveal pre {
    	display: block;
    	width: 100%;
    	margin: 0.6em 0;
    	background: var(--cerea-surface);
    	border-radius: 10px;
    	box-shadow: none;
    	font-size: 0.6em;
    	line-height: 1.45;
    	text-align: left;
    }
    .reveal pre code {
    	display: block;
    	padding: 0.8em 1em;
    	max-height: 480px;
    	overflow: hidden;
    	background: none;
    	font-size: 1em;
    	color: var(--r-main-color);
    }
    .reveal table {
    	border-collapse: collapse;
    	margin: 0.5em 0;
    	font-size: 0.8em;
    }
    .reveal th,
    .reveal td {
    	padding: 0.35em 0.8em;
    	border-bottom: 2px solid var(--cerea-surface);
    	text-align: left;
    }
    .reveal th {
    	color: var(--r-heading-color);
    	border-bottom-color: var(--cerea-accent);
    }
    .reveal aside.notes {
    	display: none;
    }
    .reveal .progress {
    	color: var(--cerea-accent);
    	height: 5px;
    }
    .reveal-viewport {
    	background: var(--r-background-color);
    }
    """#
    static let base = #"""
    html,
    body {
    	margin: 0;
    	height: 100%;
    	background: var(--r-background-color, #fff);
    	overflow: hidden;
    }
    .reveal {
    	width: 100% !important;
    	height: 100% !important;
    }
    .hljs-comment,
    .hljs-quote {
    	color: var(--cerea-muted);
    	font-style: italic;
    }
    .hljs-keyword,
    .hljs-selector-tag,
    .hljs-literal,
    .hljs-built_in,
    .hljs-name {
    	color: var(--cerea-accent);
    	font-weight: 600;
    }
    .hljs-string,
    .hljs-title,
    .hljs-section,
    .hljs-attr,
    .hljs-symbol,
    .hljs-bullet,
    .hljs-addition {
    	color: color-mix(in srgb, var(--cerea-accent) 55%, var(--r-main-color));
    }
    .hljs-number,
    .hljs-type,
    .hljs-params,
    .hljs-variable,
    .hljs-template-variable,
    .hljs-meta {
    	color: color-mix(in srgb, var(--cerea-accent) 30%, var(--r-heading-color));
    }
    .hljs-deletion {
    	color: #dc2626;
    }
    .reveal .slides section.title {
    	text-align: left;
    }
    .reveal .slides section.title h1 {
    	font-size: 2.8em;
    }
    .reveal .slides section.title h1 + p,
    .reveal .slides section.title h2 + p {
    	color: var(--cerea-muted);
    	font-size: 1.1em;
    }
    .reveal .slides section.title h1::after {
    	content: "";
    	display: block;
    	width: 3.2em;
    	height: 8px;
    	margin-top: 0.35em;
    	border-radius: 4px;
    	background: var(--cerea-accent);
    }
    .reveal .slides section.section {
    	border-left: 14px solid var(--cerea-accent);
    	padding-left: 1.1em;
    	box-sizing: border-box;
    }
    .reveal .slides section.section h1,
    .reveal .slides section.section h2 {
    	font-size: 2.4em;
    	margin: 0;
    }
    .reveal .slides section.section p {
    	color: var(--cerea-muted);
    	font-size: 1.1em;
    	margin-top: 0.5em;
    }
    .reveal .slides section.two-columns.present {
    	display: block !important;
    	column-count: 2;
    	column-gap: 1.6em;
    	column-fill: balance;
    }
    .reveal .slides section.two-columns > h1,
    .reveal .slides section.two-columns > h2,
    .reveal .slides section.two-columns > h3 {
    	column-span: all;
    }
    .reveal .slides section.two-columns hr {
    	break-after: column;
    	border: 0;
    	height: 0;
    	margin: 0;
    	visibility: hidden;
    }
    .reveal .slides section.two-columns > * {
    	break-inside: avoid-column;
    }
    .reveal .slides section.image-left.present,
    .reveal .slides section.image-right.present {
    	display: grid !important;
    	grid-template-columns: 1fr 1fr;
    	column-gap: 1.4em;
    	align-content: center;
    	align-items: center;
    }
    .reveal .slides section.image-left > *,
    .reveal .slides section.image-right > * {
    	min-width: 0;
    }
    .reveal .slides section.image-left > *:not(p:has(> img)),
    .reveal .slides section.image-left > pre {
    	grid-column: 2;
    }
    .reveal .slides section.image-right > *:not(p:has(> img)),
    .reveal .slides section.image-right > pre {
    	grid-column: 1;
    }
    .reveal .slides section.image-left > p:has(> img) {
    	grid-column: 1;
    	grid-row: 1 / span 20;
    	margin: 0;
    }
    .reveal .slides section.image-right > p:has(> img) {
    	grid-column: 2;
    	grid-row: 1 / span 20;
    	margin: 0;
    }
    .reveal .slides section.image-left > p:has(> img) img,
    .reveal .slides section.image-right > p:has(> img) img {
    	width: 100%;
    	max-height: 68vh;
    	object-fit: cover;
    	margin: 0;
    }
    .reveal .slides section.quote {
    	text-align: left;
    }
    .reveal .slides section.quote blockquote {
    	background: none;
    	border-left: 0;
    	padding: 0;
    	font-size: 1.5em;
    	line-height: 1.3;
    	font-style: italic;
    	color: var(--r-heading-color);
    }
    .reveal .slides section.quote blockquote::before {
    	content: "\201C";
    	display: block;
    	font-size: 3em;
    	line-height: 0.6;
    	color: var(--cerea-accent);
    	font-style: normal;
    }
    .reveal .slides section.quote blockquote + p {
    	color: var(--cerea-muted);
    	margin-top: 0.8em;
    }
    .reveal .slides section.big-number {
    	text-align: center;
    }
    .reveal .slides section.big-number h1,
    .reveal .slides section.big-number h2 {
    	font-size: 6em;
    	line-height: 1;
    	color: var(--cerea-accent);
    	margin: 0 0 0.1em;
    	letter-spacing: -0.03em;
    }
    .reveal .slides section.big-number p {
    	color: var(--cerea-muted);
    	font-size: 1.1em;
    }
    .cerea-logo {
    	position: absolute;
    	right: 3vmin;
    	bottom: 3vmin;
    	height: 7vmin;
    	max-width: 22vmin;
    	object-fit: contain;
    	z-index: 20;
    	pointer-events: none;
    }
    .cerea-notes {
    	position: absolute;
    	left: 0;
    	right: 0;
    	bottom: 0;
    	z-index: 30;
    	max-height: 45%;
    	overflow: auto;
    	padding: 12px 16px;
    	font:
    		14px/1.5 system-ui,
    		sans-serif;
    	background: rgba(17, 20, 28, 0.96);
    	color: #e8ebf2;
    	border-top: 2px solid var(--cerea-accent, #7c5cff);
    	white-space: pre-wrap;
    }
    .cerea-notes[hidden] {
    	display: none;
    }
    .reveal .slides.md > section {
    	box-sizing: border-box;
    	padding-left: 6%;
    	padding-right: 6%;
    }
    html.print-pdf,
    html.print-pdf body {
    	height: auto;
    	overflow: visible;
    }
    @media print {
    	* {
    		-webkit-print-color-adjust: exact;
    		print-color-adjust: exact;
    	}
    	.cerea-printbar,
    	.cerea-notes {
    		display: none !important;
    	}
    }
    .cerea-printbar {
    	position: fixed;
    	top: 0;
    	left: 0;
    	right: 0;
    	z-index: 100;
    	display: flex;
    	align-items: center;
    	gap: 12px;
    	padding: 8px 12px;
    	background: #111827;
    	color: #f3f4f6;
    	font:
    		14px/1.4 system-ui,
    		sans-serif;
    }
    .cerea-printbar button {
    	font: inherit;
    	padding: 6px 12px;
    	border: 0;
    	border-radius: 6px;
    	background: #7c3aed;
    	color: #fff;
    	cursor: pointer;
    }
    @media screen {
    	html.print-pdf .reveal {
    		margin-top: 48px;
    	}
    }
    .reveal .slides .cerea-cols {
    	display: grid;
    	grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
    	gap: 0 56px;
    	align-items: center;
    	margin-top: 0.6em;
    	text-align: left;
    }
    .reveal .slides .cerea-col > :first-child {
    	margin-top: 0;
    }
    .reveal .slides .cerea-col > :last-child {
    	margin-bottom: 0;
    }
    .reveal .slides .cerea-col img {
    	display: block;
    	max-width: 100%;
    	max-height: 460px;
    	height: auto;
    	margin: 0 auto;
    }
    """#
}
