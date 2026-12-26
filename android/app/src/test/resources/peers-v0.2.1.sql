CREATE TABLE IF NOT EXISTS profiles (
                id TEXT PRIMARY KEY NOT NULL, public_key BLOB NOT NULL,
                username TEXT NOT NULL, name TEXT NOT NULL, bio TEXT NOT NULL,
                post_visibility INTEGER NOT NULL CHECK(post_visibility BETWEEN 1 AND 2),
                connection_count INTEGER NOT NULL, revision INTEGER NOT NULL,
                format_version INTEGER NOT NULL, signature BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS app_state (
                key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL REFERENCES profiles(id));
CREATE TABLE IF NOT EXISTS profile_photos (
                profile_id TEXT PRIMARY KEY NOT NULL REFERENCES profiles(id), image_hash BLOB NOT NULL,
                revision INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS posts (
        id TEXT PRIMARY KEY NOT NULL, poster_id TEXT NOT NULL REFERENCES profiles(id),
        description TEXT NOT NULL, post_visibility INTEGER NOT NULL CHECK(post_visibility IN (1, 2)),
        images TEXT NOT NULL, received_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL);
CREATE INDEX IF NOT EXISTS feed_received_at ON posts(received_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS feed_created_at ON posts(created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS author_received_at ON posts(poster_id, received_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS author_created_at ON posts(poster_id, created_at DESC, id DESC);
CREATE TABLE IF NOT EXISTS feed_settings (id INTEGER PRIMARY KEY, sort TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS post_files (
        post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE, name TEXT NOT NULL,
        PRIMARY KEY(post_id, name));
CREATE TABLE IF NOT EXISTS comments (
        id TEXT PRIMARY KEY NOT NULL, post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
        author_id TEXT NOT NULL REFERENCES profiles(id), body TEXT NOT NULL,
        created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL);
CREATE INDEX IF NOT EXISTS comments_post ON comments(post_id);
CREATE TABLE IF NOT EXISTS likes (
        post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
        profile_id TEXT NOT NULL REFERENCES profiles(id), is_liked INTEGER NOT NULL,
        sequence INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL,
        PRIMARY KEY(post_id, profile_id));
CREATE TABLE IF NOT EXISTS deletions (
        entity_kind TEXT NOT NULL CHECK(entity_kind IN ('post', 'comment')), entity_id TEXT NOT NULL,
        author_id TEXT NOT NULL REFERENCES profiles(id), deleted_at INTEGER NOT NULL,
        sequence INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL,
        PRIMARY KEY(entity_kind, entity_id, author_id));
CREATE TABLE IF NOT EXISTS connections (
                profile_id TEXT NOT NULL REFERENCES profiles(id), connected_profile_id TEXT NOT NULL REFERENCES profiles(id),
                is_connected INTEGER NOT NULL, sequence INTEGER NOT NULL,
                format_version INTEGER NOT NULL, signature BLOB NOT NULL,
                PRIMARY KEY(profile_id, connected_profile_id));
CREATE TABLE IF NOT EXISTS sync_metadata (
                profile_id TEXT PRIMARY KEY NOT NULL, last_sync_at INTEGER NOT NULL);

INSERT INTO profiles VALUES ('me', X'00FF', 'alice', 'Alice', 'bio', 2, 1, 3, 1, X'01');
INSERT INTO profiles VALUES ('peer', X'AB', 'bob', 'Bob', '', 1, 1, 2, 1, X'02');
INSERT INTO app_state VALUES ('current_profile_id', 'me');
INSERT INTO profile_photos VALUES ('me', X'03', 1, 1, X'04');
INSERT INTO connections VALUES ('me', 'peer', 1, 2, 1, X'05');
INSERT INTO posts VALUES ('post', 'me', 'Hello', 2, '[]', 100, 90, 1, X'06');
INSERT INTO post_files VALUES ('post', 'image.jpg');
INSERT INTO comments VALUES ('comment', 'post', 'peer', 'Hi', 99, 1, X'07');
INSERT INTO likes VALUES ('post', 'peer', 1, 2, 1, X'08');
INSERT INTO deletions VALUES ('post', 'gone', 'me', 80, 1, 1, X'09');
INSERT INTO feed_settings VALUES (1, 'created');
INSERT INTO sync_metadata VALUES ('peer', 100);
