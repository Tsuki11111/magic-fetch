"""支持 `python -m magic_fetch` 运行。"""

import sys

from magic_fetch.cli.main import main

if __name__ == "__main__":
    sys.exit(main())
