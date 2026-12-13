"""Content persistence for launchers supporting preserved-namespace restart."""


def test_content_and_deletions_survive_process_restart(restart_app, app, photo_bytes, gallery):
    app.create_profile(postVisibility=2)
    deleted_post = app.create_post("Delete this post", [photo_bytes] * 5)
    app.add_comment(deleted_post["id"], "Remove with post")
    app.toggle_like(deleted_post["id"])
    survivor = app.create_post("Keep this post", gallery)
    assert survivor["postVisibility"] == 2
    profile = app.update_post_visibility(1)
    deleted_comment = app.add_comment(survivor["id"], "Delete this comment")
    app.add_comment(survivor["id"], "Keep this comment")
    app.toggle_like(survivor["id"])
    app.delete_post(deleted_post["id"])
    app.delete_comment(deleted_comment["id"])
    before = app.storage()
    assert len(before["deletions"]) == 2
    assert before["validDeletionSignatures"] is True

    restart_app()

    assert app.get_profile() == profile
    assert app.get_feed() == [survivor]
    assert app.storage() == before
    assert all(app.image_exists(image["hash"]) for image in survivor["images"])
    assert all(not app.image_exists(image["hash"]) for image in deleted_post["images"])
    response = app.request("POST", "/likes/toggle", json={"id": survivor["id"]})
    assert app.expect(response, 200) == {"liked": False}
    likes = app.storage()["likes"]
    assert len(likes) == 1
    assert likes[0]["sequence"] == 2
    app.add_comment(survivor["id"], "Signing still works after restart")
    app.delete_post(survivor["id"])
    assert app.get_feed() == []
    assert all(not app.image_exists(image["hash"]) for image in survivor["images"])
    assert app.storage()["validDeletionSignatures"] is True
