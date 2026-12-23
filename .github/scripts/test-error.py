# Show the first failing test in the Actions check summary, even without log access.
import pathlib, re, sys
lines = pathlib.Path(sys.argv[1]).read_text(errors='replace').splitlines()
start = next((i for i, line in enumerate(lines) if re.search(
    r'--- FAIL:|panic:|EXCEPTION CAUGHT|Expected:|Error:|Unhandled exception', line)), max(0, len(lines)-12))
message = '\n'.join(lines[start:start+20])[:1800] or 'No test output'
print('::error title=Android test failure::' + message.replace('%', '%25').replace('\n', '%0A'))
