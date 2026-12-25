#!/bin/sh
apk add --no-cache py3-pillow py3-numpy 2>/dev/null
python3 -c 'import PIL; import numpy; print("READY")'
