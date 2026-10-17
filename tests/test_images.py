"""Image policy exercised through the same application API on both platforms."""
import base64
import hashlib
import struct
import zlib

import pytest

from test_peer_sync import prepare, discover, connect, wait_post


def png(width, height):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    # A real RGB image; no image-library dependency in the shared suite.
    row = b'\0' + bytes(value for x in range(width) for value in (x % 256, (x * 7) % 256, 128))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(row * height, 0)) + chunk(b'IEND', b''))


def jpeg_dimensions(data):
    assert data[:2] == b'\xff\xd8'
    offset = 2
    while offset < len(data):
        assert data[offset] == 255
        marker = data[offset + 1]
        offset += 2
        length = int.from_bytes(data[offset:offset + 2], 'big')
        if marker in (0xC0, 0xC1, 0xC2):
            return struct.unpack('>HH', data[offset + 3:offset + 7])[::-1]
        offset += length
    raise AssertionError('Missing JPEG dimensions')


@pytest.mark.parametrize('payload', [b'not an image', b'%PDF-1.7', b'\x89PNG\r\n\x1a\n'],
                         ids=['arbitrary-bytes', 'pdf', 'truncated-png'])
@pytest.mark.parametrize('path', ['/profile', '/posts'])
def test_invalid_image_upload_does_not_change_storage(app, payload, path):
    if path == '/posts':
        app.create_profile()
    fields = {'username': 'alice', 'name': 'Alice'} if path == '/profile' else {'description': 'Invalid'}
    before = app.storage() if path == '/posts' else None
    response = app.request('POST', path, json={**fields, **({'imageBase64': base64.b64encode(payload).decode()} if path == '/profile'
                                   else {'imagesBase64': [base64.b64encode(payload).decode()]})})
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    if path == '/posts':
        assert app.storage() == before
    else:
        assert app.health()['profileState'] == 'needsProfile'
        app.create_profile()  # Rejection must not leave a persisted partial profile.


def test_large_upload_is_resized_compressed_and_signed_after_encoding(app):
    app.create_profile()
    original = png(2000, 1200)
    post = app.create_post('Large photo', original)
    encoded = base64.b64decode(post['images'][0]['imageBase64'])
    assert jpeg_dimensions(encoded) == (1600, 960)
    assert len(encoded) < len(original) / 2
    assert len(encoded) <= 2 * 1024 * 1024
    assert base64.b64decode(app.storage()['posts'][0]['images'][0]['hash']) == hashlib.sha256(encoded).digest()
    assert app.get_feed() == [post]


def test_compressed_photo_sync_preserves_signed_bytes(peer_apps):
    alice, bob, relay = prepare(peer_apps)
    post = alice.create_post('Compressed before signing', png(2000, 1200))
    encoded = base64.b64decode(post['images'][0]['imageBase64'])
    assert jpeg_dimensions(encoded) == (1600, 960)
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, post, encoded)


def test_profile_photo_upload_is_resized_and_signed_after_encoding(app):
    profile = app.create_profile(imageBase64=base64.b64encode(png(1000, 600)).decode())
    photos = app.export_bundle(profile['id'])['profilePhotos']
    assert len(photos) == 1
    photo = photos[0]
    encoded = base64.b64decode(photo['data'])
    width, height = jpeg_dimensions(encoded)
    assert width == 512
    assert height in (307, 308)  # Native resizing may round the fractional pixel differently.
    assert base64.b64decode(photo['photo']['imageHash']) == hashlib.sha256(encoded).digest()


def test_upload_over_dimension_limit_is_rejected_without_saving(app):
    app.create_profile()
    response = app.request('POST', '/posts', json={
        'description': 'Too wide', 'imagesBase64': [base64.b64encode(png(20001, 1)).decode()],
    })
    assert app.expect(response, 400)['error']['code'] == 'invalid_image'
    assert app.get_feed() == []
