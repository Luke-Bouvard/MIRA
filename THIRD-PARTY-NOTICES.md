# Third-party notices

MIRA ships the components below. The build downloads each one in a pinned version and checks it against the SHA-256 hash in `build/dependencies.psd1`. They are not stored in this repository.

Development tools (Pester, PSScriptAnalyzer, snmpsim, Playwright, pytest) are not shipped and are not listed here.

## SharpSnmpLib

* Package: `Lextm.SharpSnmpLib` 12.5.8 from NuGet
* Shipped file: `lib/SharpSnmpLib.dll` (from `lib/net8.0/` in the package)
* License: MIT
* Project: https://github.com/lextudio/sharpsnmplib
* License text source: the package carries only the license expression `MIT`, so the text below comes from the repository at the commit the package names, https://raw.githubusercontent.com/lextudio/sharpsnmplib/c1d30bd21a4b9b4cede785f4ec57da4fa6869495/LICENSE

```text
The MIT License (MIT)

Copyright (c) 2008-2024 Malcolm Crowe, Lex Li, and other contributors.
Copyright (c) 2018-2024 LeXtudio Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## vis-network

* Package: `vis-network` 10.1.5 from npm
* Shipped file: `Data/report/vendor/vis-network.min.js` (from `package/standalone/umd/` in the package), embedded in generated reports
* License: dual licensed `Apache-2.0 OR MIT`. MIRA uses it under the MIT license.
* Project: https://github.com/visjs/vis-network
* License text source: `package/LICENSE-MIT` in the npm package, also shipped as `Data/report/vendor/vis-network.LICENSE-MIT`

```text
The MIT License (MIT)

Copyright (c) 2014-2017 Almende B.V.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
