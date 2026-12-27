"""How mac/install.sh waits for launchd. Only its two functions run, in a shell without a real launchctl."""
from pathlib import Path
import re
import subprocess

import pytest

# The old copy stays for a few calls after bootout. Until it is gone, bootstrap fails as it does on a Mac.
FAKE = r'''
set -euo pipefail
domain=gui/0 label=test agent=plist
sleep() { :; }
launchctl() {
    echo "$1" >&3
    case $1 in
        print) ((left > 0)) || return 113
               if [[ -n $leaving && -z $stuck ]]; then left=$((left-1)); fi ;;
        bootout) if [[ -n $leaving ]]; then echo 'Boot-out failed: 36' >&2; return 36; fi
                 leaving=1 ;;
        bootstrap) if ((left > 0)) || [[ $(grep -c "" "$tries") -lt $busy ]]; then
                       echo >> "$tries"; echo 'Bootstrap failed: 5: Input/output error' >&2; return 5
                   fi ;;
    esac
}
'''


def functions():
    found = re.findall(r'^(?:un)?load\(\) \{\n.*?^\}\n', Path('mac/install.sh').read_text(), re.M | re.S)
    assert len(found) == 2
    return ''.join(found)


def run(tmp_path, left=0, busy=0, stuck=''):
    # bootstrap runs in a subshell, so its tries are counted in a file.
    tries = tmp_path/'tries'
    tries.write_text('')
    script = f'left={left} busy={busy} stuck={stuck} leaving= tries={tries.name}\n{FAKE}{functions()}unload\nload\n'
    calls = tmp_path/'calls'
    result = subprocess.run(['/bin/bash', '-c', f'exec 3>calls\n{script}'], cwd=tmp_path, env={'PATH': '/usr/bin'},
                            capture_output=True, text=True, timeout=30)
    return result, calls.read_text().split()


@pytest.mark.parametrize('left,busy', [(0, 0), (1, 0), (5, 0), (5, 3), (0, 1)])
def test_waits_for_the_old_copy(tmp_path, left, busy):
    result, calls = run(tmp_path, left, busy)
    assert result.returncode == 0 and not result.stderr
    assert ('bootout' in calls) == (left > 0) and calls.count('bootstrap') == busy+1


def test_says_when_it_fails(tmp_path):
    result, calls = run(tmp_path, left=1, stuck='1')
    assert result.returncode == 1 and 'does not quit' in result.stderr and 'bootstrap' not in calls
    result, _ = run(tmp_path, busy=99)
    assert result.returncode == 1 and 'Input/output error' in result.stderr and 'not running' in result.stderr
