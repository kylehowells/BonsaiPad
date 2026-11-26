import Foundation

enum RuntimeDiagnostics {
	/// Exercises the same tool boundary used by the agent and Terminal.
	static func run(shell: WorkspaceShell) async -> [String: String] {
		var results: [String: String] = [:]
		let scripts: [(String, String)] = [
			("swift", "swift -e 'let numbers = [1, 2, 3, 4]; print(numbers.map { $0 * 2 }.reduce(0, +))'"),
			("python", """
mkdir -p 'Runtime Examples'
cat <<'PY' > 'Runtime Examples/build page.py'
import csv, io, json, sqlite3, subprocess, sys
from pathlib import Path
rows = list(csv.DictReader(io.StringIO('name,score\\nAda,42\\nGrace,84\\n')))
db = sqlite3.connect(':memory:')
db.execute('create table scores(name, score)')
db.executemany('insert into scores values (?, ?)', [(r['name'], int(r['score'])) for r in rows])
total = db.execute('select sum(score) from scores').fetchone()[0]
Path('Runtime Examples/data.json').write_text(json.dumps({'total': total, 'rows': rows}))
Path('Runtime Examples/index.html').write_text('''<!doctype html><html><meta name="viewport" content="width=device-width"><title>Python workshop</title><style>body{font:20px system-ui;background:#15283b;color:#e7efff;padding:40px}button{font:inherit;padding:12px;border-radius:9px;background:#d8a451;border:2px solid #ffe1a7}pre{background:#0c1a28;padding:20px;border:1px solid #52708c}</style><h1>Built by Python on iPad</h1><button onclick="this.textContent='Clicked '+(++window.count)">Test interaction</button><pre id="data">Loading local JSON…</pre><script>window.count=0;fetch('data.json').then(r=>r.json()).then(d=>{document.getElementById('data').textContent=JSON.stringify(d,null,2);console.log('Python page loaded',d.total)})</script></html>''')
print('PYTHON_OK', total, json.dumps(rows))
child = subprocess.run([sys.executable, '-c', 'print("CHILD_OK")'], capture_output=True, text=True, check=True)
print(child.stdout.strip())
PY
python3 'Runtime Examples/build page.py'
"""),
			("lua", "lua -e 'local t={6,7}; print(\"LUA_OK\", t[1]*t[2])'"),
			("c", """
cat <<'C' > 'Runtime Examples/hello.c'
#include <stdio.h>
int main(void) { puts("C_OK 42"); return 0; }
C
linux -c 'cd /workspace; tcc "Runtime Examples/hello.c" -o "Runtime Examples/hello-tcc" && "Runtime Examples/hello-tcc"; gcc "Runtime Examples/hello.c" -o "Runtime Examples/hello-gcc" && "Runtime Examples/hello-gcc"'
"""),
			("go", """
cat <<'GO' > 'Runtime Examples/hello.go'
package main
import "fmt"
func main() { fmt.Println("GO_OK", 6*7) }
GO
go run 'Runtime Examples/hello.go'
"""),
			("exit", "python3 -c 'import sys; print(\"EXPECTED_ERROR\", file=sys.stderr); sys.exit(7)'"),
			("linux-shell", "linux -c 'printf \"SHELL_OK\\n\" | grep SHELL; pwd; ls \"Runtime Examples\"'")
		]
		for (name, script): (String, String) in scripts {
			let start: Date = Date()
			results[name] = await shell.run(script)
			results[name + "-seconds"] = String(format: "%.2f", Date().timeIntervalSince(start))
			if let data: Data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
				try? data.write(to: AppPaths.diagnostics.appendingPathComponent("runtimes-test.json"), options: .atomic)
			}
		}
		return results
	}
}
