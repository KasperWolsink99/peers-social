# Image storage policy

The application validates image bytes on both Android and iOS, including calls
through the Debug HTTP adapter. File names, extensions and MIME types do not
establish that a file is an image: a native image decoder must successfully decode
it. This applies to post uploads, profile creation and profile photo updates.

Uploads accept at most 12 MiB of encoded data, dimensions up to 20,000 pixels per
axis and at most 80 million source pixels. Bounds are checked before decoding
pixels; downsampling bounds decoding memory. Posts are resized to a longest edge
of 1,600 pixels and profile photos to 512 pixels, retaining aspect ratio without
upscaling. Larger images are encoded as JPEG at quality 80%. An image already
within the dimension limit and at most 256 KiB is decoded for validation and kept
unchanged to avoid enlarging it. JPEG encoding normalizes image orientation.
Processed images must fit within 2 MiB. Animated uploads requiring conversion
become a still image; JPEG output does not preserve transparency.

Normalization happens before hashing, signing and saving. Incoming sync images
must decode successfully, fit within 2 MiB, and obey the applicable post/profile
pixel limit as well as pass existing hash and signature checks. Received bytes
are never recompressed: doing so would invalidate the author's signature.
Invalid posts or photo updates are skipped while other records continue syncing;
a rejected photo does not reject its profile. Previously stored oversized images
are not rewritten by this feature.

The HTTP adapter returns HTTP 400 with `invalid_image` for rejected upload images.
Validation runs before profile/post records are saved, so a failed validation
leaves existing content intact. This limit applies to individual encoded images;
it is not a total disk quota or a limit on the aggregate sync packet size.

Shared scenarios in `tests/test_images.py` cover arbitrary files, PDFs and truncated
PNG uploads for posts and profiles, persisted compressed dimensions/size/hash,
and unchanged signed bytes after peer sync. Android JVM scenarios use Robolectric
to exercise native image APIs and cover profile/post sizes, small images, malformed
input, sync byte limits and signed non-image records alongside valid content.
