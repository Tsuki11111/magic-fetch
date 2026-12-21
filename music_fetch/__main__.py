"""支持 `python -m music_fetch` 运行。"""

import sys

from music_fetch.cli.main import main

if __name__ == "__main__":
    sys.exit(main())
