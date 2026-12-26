"""Image policy exercised through the same application API on both platforms."""
import base64
import hashlib
from io import BytesIO
from random import Random

import pytest
from PIL import Image

from support.client import wait_until
from test_peer_sync import prepare, discover, connect, wait_post


MAX_BYTES = 2 * 1024 * 1024
POST_SIZE = (1200, 1500)


def png(image, **options):
    buffer = BytesIO()
    image.save(buffer, 'PNG', **options)
    return buffer.getvalue()


def checked_jpeg(data, size=POST_SIZE):
    assert len(data) <= MAX_BYTES
    image = Image.open(BytesIO(data))
    assert image.format == 'JPEG'
    assert image.size == size
    image.load()
    return image


@pytest.mark.parametrize('payload', [b'not an image', b'%PDF-1.7', b'\x89PNG\r\n\x1a\n'],
                         ids=['arbitrary-bytes', 'pdf', 'truncated-png'])
@pytest.mark.parametrize('path', ['/profile', '/posts'])
def test_invalid_image_upload_does_not_change_storage(app, payload, path):
    if path == '/posts':
        app.create_profile()
    fields = {'username': 'alice', 'name': 'Alice'} if path == '/profile' else {'description': 'Invalid'}
    before = app.storage() if path == '/posts' else None
    invalid_profile_crop = {"left": 0.0, "top": 0.0, "width": 1.0, "height": 1.0}
    invalid_post_crop = {"left": 0.0, "top": 0.0, "width": 0.8, "height": 1.0}
    response = app.request('POST', path, json={**fields, **(
        {'imageBase64': base64.b64encode(payload).decode(), 'imageCrop': invalid_profile_crop} if path == '/profile'
        else {'imagesBase64': [base64.b64encode(payload).decode()], 'imageCrops': [invalid_post_crop]})})
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    if path == '/posts':
        assert app.storage() == before
    else:
        assert app.health()['profileState'] == 'needsProfile'
        app.create_profile()  # Rejection must not leave a persisted partial profile.


def test_large_upload_is_resized_compressed_and_signed_after_encoding(app):
    app.create_profile()
    original = png(Image.new('RGB', (2000, 2500), 'blue'), compress_level=0)
    assert len(original) > 12 * 1024 * 1024
    post = app.create_post('Large photo', original)
    encoded = base64.b64decode(post['images'][0]['imageBase64'])
    image = checked_jpeg(encoded)
    assert image.getpixel((600, 750)) == pytest.approx((0, 0, 255), abs=5)
    assert base64.b64decode(app.storage()['posts'][0]['images'][0]['hash']) == hashlib.sha256(encoded).digest()
    assert app.get_feed() == [post]


def test_small_photo_fills_post_frame(app):
    app.create_profile()
    post = app.create_post('Small photo', png(Image.new('RGB', (16, 20), 'red')))
    image = checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))
    for point in [(0, 0), (1199, 1499)]:
        assert image.getpixel(point) == pytest.approx((255, 0, 0), abs=5)


def test_landscape_photo_is_center_cropped_without_stretching(app):
    app.create_profile()
    # The central 800 x 1000 region should fill the frame. The square stays square.
    source = Image.new('RGB', (2000, 1000), 'red')
    source.paste('blue', (600, 0, 1400, 1000))
    source.paste('white', (900, 400, 1100, 600))
    post = app.create_post('Landscape', png(source))
    image = checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))
    for point in [(15, 750), (1185, 750), (430, 750), (770, 750), (600, 580), (600, 920)]:
        assert image.getpixel(point) == pytest.approx((0, 0, 255), abs=5)
    for point in [(470, 620), (730, 880)]:
        assert image.getpixel(point) == pytest.approx((255, 255, 255), abs=5)


def test_selected_crop_region_fills_post_frame(app):
    app.create_profile()
    source = Image.new('RGB', (1000, 625), 'red')
    source.paste('blue', (0, 0, 500, 625))
    crop = {'left': 0.0, 'top': 0.0, 'width': 0.5, 'height': 1.0}
    post = app.create_post('Left half', png(source), crops=[crop])
    image = checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))
    for point in [(0, 0), (1199, 1499), (600, 100), (600, 1400)]:
        assert image.getpixel(point) == pytest.approx((0, 0, 255), abs=5)


def test_gallery_keeps_independent_corner_and_center_crops(app):
    app.create_profile()
    source = Image.new('RGB', (480, 600), 'black')
    regions = [(0, 0), (360, 0), (0, 450), (360, 450), (180, 225)]
    colors = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255)]
    crops = []
    for (x, y), color in zip(regions, colors):
        source.paste(color, (x, y, x + 120, y + 150))
        crops.append(dict(left=x / 480, top=y / 600, width=0.25, height=0.25))
    post = app.create_post('Five crops', [png(source)] * 5, crops=crops)
    assert len(post['images']) == 5
    for item, color in zip(post['images'], colors):
        image = checked_jpeg(base64.b64decode(item['imageBase64']))
        for point in [(20, 20), (1179, 1479), (600, 750)]:
            assert image.getpixel(point) == pytest.approx(color, abs=6)


@pytest.mark.parametrize('orientation, expected', [
    (1, 'red'), (2, 'blue'), (3, 'lime'), (4, 'yellow'),
    (5, 'red'), (6, 'yellow'), (7, 'lime'), (8, 'blue'),
])
def test_large_photo_crop_uses_oriented_top_left(app, orientation, expected):
    app.create_profile()
    source = Image.new('RGB', (4000, 3000), 'red')
    source.paste('blue', (2000, 0, 4000, 1500))
    source.paste('yellow', (0, 1500, 2000, 3000))
    source.paste('lime', (2000, 1500, 4000, 3000))
    exif = Image.Exif()
    exif[274] = orientation
    buffer = BytesIO()
    source.save(buffer, 'JPEG', exif=exif)
    width, height = source.size if orientation <= 4 else source.size[::-1]
    crop = dict(left=0, top=0, width=1200 / width, height=1500 / height)
    post = app.create_post('Oriented corner', buffer.getvalue(), crops=[crop])
    image = checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))
    color = Image.new('RGB', (1, 1), expected).getpixel((0, 0))
    for point in [(20, 20), (1179, 1479)]:
        assert image.getpixel(point) == pytest.approx(color, abs=8)


def test_zoomed_crop_preserves_single_pixel_detail(app):
    app.create_profile()
    source = Image.new('RGB', (4000, 3000), 'black')
    # Whole-image downsampling loses the alternating lines in this 1:1 crop.
    for x in range(1400, 2600, 2):
        source.paste('white', (x, 750, x + 1, 2250))
    crop = dict(left=0.35, top=0.25, width=0.3, height=0.5)
    post = app.create_post('Fine detail', png(source), crops=[crop])
    image = checked_jpeg(base64.b64decode(post['images'][0]['imageBase64'])).convert('L')
    for x in range(580, 620, 2):
        assert image.getpixel((x, 750)) - image.getpixel((x + 1, 750)) > 180


@pytest.mark.parametrize('size', [(8192, 302), (302, 8192)], ids=['wide', 'tall'])
def test_profile_crop_at_far_edge_of_panorama(app, size):
    width, height = size
    source = Image.new('RGB', size, 'red')
    source.paste('blue', (width - 200, height - 200, width, height))
    crop = dict(left=1 - 200 / width, top=1 - 200 / height, width=200 / width, height=200 / height)
    profile = app.create_profile(imageBase64=base64.b64encode(png(source)).decode(), imageCrop=crop)
    photo = app.export_bundle(profile['id'])['profilePhotos'][0]
    image = checked_jpeg(base64.b64decode(photo['data']), (512, 512))
    for point in [(10, 10), (501, 501)]:
        assert image.getpixel(point) == pytest.approx((0, 0, 255), abs=6)


@pytest.mark.parametrize('field, value', [
    ('width', 0), ('height', 0), ('width', -0.5), ('height', -0.5),
    ('left', -0.1), ('top', -0.1), ('left', 0.6), ('top', 0.6),
])
def test_invalid_crop_leaves_feed_unchanged(app, field, value):
    app.create_profile()
    crop = dict(left=0, top=0, width=0.5, height=0.5)
    crop[field] = value
    response = app.request('POST', '/posts', json={
        'description': 'Invalid crop',
        'imagesBase64': [base64.b64encode(png(Image.new('RGB', (80, 100)))).decode()],
        'imageCrops': [crop],
    })
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    assert app.get_feed() == []


def test_missing_or_invalid_crop_is_rejected_as_invalid_image(app):
    source = png(Image.new('RGB', (1000, 600), 'red'))
    encoded = base64.b64encode(source).decode()
    response = app.request('POST', '/profile', json={
        'username': 'alice', 'name': 'Alice', 'imageBase64': encoded,
        'imageCrop': {'left': 0.8, 'top': 0.0, 'width': 0.5, 'height': 0.5},
    })
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    assert app.health()['profileState'] == 'needsProfile'
    app.create_profile()
    response = app.request('POST', '/posts', json={
        'description': 'No crop', 'imagesBase64': [encoded],
    })
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    response = app.request('POST', '/posts', json={
        'description': 'Wrong aspect', 'imagesBase64': [encoded],
        'imageCrops': [{'left': 0.0, 'top': 0.0, 'width': 1.0, 'height': 1.0}],
    })
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'


def test_detailed_photo_is_compressed_to_fit_two_mib(app):
    app.create_profile()
    # Random full-contrast channels are hard to compress even at the target size.
    pixels = Random(42).randbytes(1200 * 1500 * 3)
    source = Image.frombytes('RGB', POST_SIZE, pixels).point(lambda value: 255 if value >= 128 else 0)
    reference = BytesIO()
    source.save(reference, 'JPEG', quality=95)
    assert reference.tell() > MAX_BYTES
    post = app.create_post('Detailed photo', png(source))
    checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))


@pytest.mark.parametrize("orientation, expected", [
    (2, (0, 0, 255)),
    (3, (0, 255, 0)),
], ids=["mirror-horizontal", "rotate-180"])
def test_frame_sized_upload_applies_orientation_before_signing(app, orientation, expected):
    # A JPEG at the target size still needs its picker transform baked into the pixels.
    source = Image.new("RGB", POST_SIZE, "red")
    source.paste("blue", (600, 0, 1200, 750))
    source.paste("lime", (600, 750, 1200, 1500))
    exif = Image.Exif()
    exif[274] = orientation
    buffer = BytesIO()
    source.save(buffer, "JPEG", exif=exif)
    app.create_profile()
    post = app.create_post("Oriented", buffer.getvalue())
    image = checked_jpeg(base64.b64decode(post["images"][0]["imageBase64"]))
    assert image.getpixel((100, 100)) == pytest.approx(expected, abs=5)
    assert image.getexif().get(274, 1) in (0, 1)


def test_post_and_profile_jpegs_without_orientation_sync_unchanged(peer_apps):
    def untagged_jpeg(size):
        buffer = BytesIO()
        Image.new("RGB", size, "orange").save(buffer, "JPEG")
        data = buffer.getvalue()
        assert 274 not in checked_jpeg(data, size).getexif()
        return data

    alice, bob, relay = peer_apps
    avatar = untagged_jpeg((512, 512))
    picture = untagged_jpeg(POST_SIZE)
    author = alice.create_profile(imageBase64=base64.b64encode(avatar).decode())
    recipient = bob.create_profile(username="bob", name="Bob")
    post = alice.create_post("No EXIF", picture)
    assert checked_jpeg(base64.b64decode(post["images"][0]["imageBase64"])).getexif().get(274, 1) in (0, 1)
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob"})
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, post)
    assert author["id"] in bob.inventory()["profilePhotos"]
    photos = bob.export_bundle(recipient["id"])["profilePhotos"]
    source_photos = alice.export_bundle(author["id"])["profilePhotos"]
    assert [base64.b64decode(photo["data"]) for photo in photos] == [
        base64.b64decode(photo["data"]) for photo in source_photos
    ]


def test_compressed_photo_sync_preserves_signed_bytes(peer_apps):
    alice, bob, relay = prepare(peer_apps)
    post = alice.create_post('Compressed before signing', png(Image.new('RGB', (2000, 1200), 'orange')))
    checked_jpeg(base64.b64decode(post['images'][0]['imageBase64']))
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, post)


def test_profile_photo_upload_is_resized_and_signed_after_encoding(app):
    source = Image.new('RGB', (1000, 600), 'red')
    source.paste('blue', (200, 0, 800, 600))
    profile = app.create_profile(imageBase64=base64.b64encode(png(source)).decode())
    photos = app.export_bundle(profile['id'])['profilePhotos']
    assert len(photos) == 1
    photo = photos[0]
    encoded = base64.b64decode(photo['data'])
    image = checked_jpeg(encoded, (512, 512))
    for point in [(10, 256), (501, 256)]:
        assert image.getpixel(point) == pytest.approx((0, 0, 255), abs=5)
    assert base64.b64decode(photo['photo']['imageHash']) == hashlib.sha256(encoded).digest()


def test_large_image_advances_only_on_receiver_requests(peer_apps):
    from test_peer_sync import sync_messages

    alice, bob, relay = prepare(peer_apps)
    source = Image.frombytes("RGB", (480, 600), Random(245).randbytes(480 * 600 * 3))
    post = alice.create_post("Multiple windows", png(source))
    encoded = base64.b64decode(post["images"][0]["imageBase64"])
    assert len(encoded) > 96 * 1024
    relay.capture_payloads("alice", "bob")
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, post)
    messages = list(sync_messages(relay.collected_payloads("alice", "bob")))
    windows = [(sender, name, fields) for sender, name, fields in messages if name in ("syncFetch", "syncImage")]
    received = bytearray()
    assert len(windows) >= 4 and len(windows) % 2 == 0
    for request, response in zip(windows[::2], windows[1::2]):
        assert request[:2] == ("bob", "syncFetch")
        assert response[:2] == ("alice", "syncImage")
        assert request[2]["offset"] == response[2]["offset"] == len(received)
        chunk = base64.b64decode(response[2]["data"])
        assert 0 < len(chunk) <= 96 * 1024
        received.extend(chunk)
        assert response[2]["last"] == (len(received) == len(encoded))
    assert received == encoded
