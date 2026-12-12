# Image storage policy

Android and iOS prepare photos when selected. The post preview, feed, carousel
and profile grid use the same 4:5 crop. Profile avatars use a square source.

| Use | JPEG dimensions | Maximum per image |
| --- | --- | --- |
| Post | 1200 × 1500 | 2 MiB |
| Profile creation and updates | 512 × 512 | 2 MiB |

The native decoder reads the image dimensions and orientation. It downsamples
large sources with an intermediate pixel budget to limit memory use. Source
dimensions and file size alone do not disqualify an upload. The app scales up
or down uniformly to fill the target and crops equally from opposite edges.
Transparency is flattened onto white and animated input becomes a still image.

Encoding starts at JPEG quality 95. If the result exceeds 2,097,152 bytes,
the app uses binary search over lower integer qualities, always encoding the
same rendered pixels. It keeps the highest fitting quality found. A decodable,
upright JPEG that already meets the frame and byte requirements can be saved
unchanged, so publishing a prepared preview does not recompress it.

Normalization precedes hashing, signing and saving. Incoming sync images must
match the same JPEG, orientation, dimension and byte requirements, decode
successfully and pass hash and signature checks. Received bytes are never
recompressed. Invalid posts or photo updates are skipped while other records
continue syncing. A rejected photo does not reject its profile.

Posts sign the ordered SHA-256 hashes of their encoded pictures. Each file is
named by its lowercase hexadecimal hash. Both apps verify the bytes on read
and before saving, preserve valid files, and treat mismatches as missing.

The Debug HTTP adapter uses the same application policy. Invalid images return
HTTP 400 with `invalid_image` before content is saved. The adapter's separate
24 MiB JSON request limit includes base64 overhead and applies only to debug
requests. The shared scenarios in [test_images.py](../tests/test_images.py)
use Pillow to generate inputs and inspect the saved JPEGs.
