# Image storage policy

Android and iOS open a crop editor after photo selection. The post preview,
feed, carousel and profile grid use the same 4:5 frame. Profile avatars use a
square frame. The editor lets the user pan and zoom (1×–5×) within the fixed
frame. The initial frame is the centered fill crop. The editor uses dimensions
from the oriented original even when the preview has been downsampled.
Multi-photo selections load one image at a time. Skip picture advances to the
next selection. Cancel discards the remaining queue and keeps completed crops.

| Use | JPEG dimensions | Maximum per image |
| --- | --- | --- |
| Post | 1200 × 1500 | 2 MiB |
| Profile creation and updates | 512 × 512 | 2 MiB |

The picker applies EXIF rotation and mirroring before cropping. When a
whole-image decode within the eight-megapixel budget would lose detail, Android
requests a decoded region and iOS renders the selected region with Core Image.
Both fall back to a downsampled whole image when region processing is unavailable. Source
dimensions and file size alone do not disqualify an upload. The app renders the
chosen crop region from the original oriented source, scaling uniformly to fill
the target frame. The crop rect must have the frame's aspect ratio and stay
inside the image. Transparency is flattened onto white and animated input
becomes a still image.

Encoding starts at JPEG quality 95. If the result exceeds 2,097,152 bytes,
the app uses binary search over lower integer qualities, always encoding the
same rendered pixels. It keeps the highest fitting quality found. A prepared
JPEG that already meets the frame and byte requirements can be saved unchanged,
so publishing a cropped preview does not recompress it.

Normalization precedes hashing, signing and saving. Incoming sync images must
match the JPEG format, raw pixel dimensions and byte limit, decode successfully
and pass hash and signature checks. Both apps display the stored pixels directly.
Missing, undefined or unexpected EXIF orientation tags do not change validation
or display. Received bytes are never rotated or recompressed. Invalid posts or
photo updates are skipped while other records continue syncing. A rejected photo
does not reject its profile.

Posts sign the ordered SHA-256 hashes of their encoded pictures. Each file is
named by its lowercase hexadecimal hash. Both apps verify the bytes on read
and before saving, preserve valid files, and treat mismatches as missing.

The Debug HTTP adapter uses the same application policy and must supply an
explicit crop for every image (`imageCrop` for profile photos, `imageCrops`
aligned with `imagesBase64` for posts). Missing, malformed or out-of-bounds
crops and invalid images return HTTP 400 with `invalid_image` before content is
saved. The adapter's separate
24 MiB JSON request limit includes base64 overhead and applies only to debug
requests. The shared scenarios in [test_images.py](../tests/test_images.py)
use Pillow to generate inputs and inspect the saved JPEGs.
