CREATE TABLE "profiles" ("id" TEXT PRIMARY KEY NOT NULL, "username" TEXT NOT NULL, "name" TEXT NOT NULL, "bio" TEXT NOT NULL, "postVisibility" INTEGER NOT NULL, "connectionCount" INTEGER NOT NULL DEFAULT (0), "publicKey" BLOB NOT NULL, "revision" INTEGER NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL);
CREATE TABLE "posts" ("id" TEXT PRIMARY KEY NOT NULL, "posterId" TEXT NOT NULL, "description" TEXT NOT NULL, "postVisibility" INTEGER NOT NULL, "images" BLOB NOT NULL, "receivedAt" REAL NOT NULL, "createdAt" REAL NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL);
CREATE INDEX feed_receivedAt ON posts(receivedAt DESC, id DESC);
CREATE INDEX author_receivedAt ON posts(posterId, receivedAt DESC, id DESC);
CREATE INDEX feed_createdAt ON posts(createdAt DESC, id DESC);
CREATE INDEX author_createdAt ON posts(posterId, createdAt DESC, id DESC);
CREATE TABLE postFiles (
    postId TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
    name TEXT NOT NULL, PRIMARY KEY(postId, name)
);
CREATE TABLE "profilePhotos" ("profileId" TEXT PRIMARY KEY NOT NULL, "imageHash" BLOB NOT NULL, "revision" INTEGER NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL, FOREIGN KEY ("profileId") REFERENCES "profiles" ("id") ON DELETE CASCADE);
CREATE TABLE "likes" ("postId" TEXT NOT NULL, "profileId" TEXT NOT NULL, "isLiked" INTEGER NOT NULL, "sequence" INTEGER NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL, PRIMARY KEY ("postId", "profileId"), FOREIGN KEY ("postId") REFERENCES "posts" ("id") ON DELETE CASCADE, FOREIGN KEY ("profileId") REFERENCES "profiles" ("id") ON DELETE CASCADE);
CREATE TABLE "connections" ("profileId" TEXT NOT NULL, "connectedProfileId" TEXT NOT NULL, "isConnected" INTEGER NOT NULL, "sequence" INTEGER NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL, PRIMARY KEY ("profileId", "connectedProfileId"), FOREIGN KEY ("profileId") REFERENCES "profiles" ("id") ON DELETE CASCADE, FOREIGN KEY ("connectedProfileId") REFERENCES "profiles" ("id") ON DELETE CASCADE);
CREATE TABLE "comments" ("id" TEXT PRIMARY KEY NOT NULL, "postId" TEXT NOT NULL, "authorId" TEXT NOT NULL, "body" TEXT NOT NULL, "createdAt" REAL NOT NULL, "formatVersion" INTEGER NOT NULL, "signature" BLOB NOT NULL, FOREIGN KEY ("postId") REFERENCES "posts" ("id") ON DELETE CASCADE, FOREIGN KEY ("authorId") REFERENCES "profiles" ("id") ON DELETE CASCADE);
CREATE TABLE deletions (
    entityKind TEXT NOT NULL CHECK (entityKind IN ('post', 'comment')),
    entityId TEXT NOT NULL,
    authorId TEXT NOT NULL,
    deletedAt REAL NOT NULL,
    sequence INTEGER NOT NULL,
    formatVersion INTEGER NOT NULL,
    signature BLOB NOT NULL,
    PRIMARY KEY (entityKind, entityId, authorId)
);
CREATE INDEX likes_postId ON likes(postId);
CREATE INDEX comments_postId ON comments(postId);
CREATE INDEX connections_profileId ON connections(profileId);
CREATE TABLE "appState" ("key" TEXT PRIMARY KEY NOT NULL, "value" TEXT NOT NULL);

INSERT INTO profiles VALUES ('me', 'alice', 'Alice', 'bio', 2, 1, X'00FF', 3, 1, X'01');
INSERT INTO profiles VALUES ('peer', 'bob', 'Bob', '', 1, 1, X'AB', 2, 1, X'02');
INSERT INTO appState VALUES ('currentProfileId', 'me');
INSERT INTO profilePhotos VALUES ('me', X'03', 1, 1, X'04');
INSERT INTO connections VALUES ('me', 'peer', 1, 2, 1, X'05');
INSERT INTO posts VALUES ('post', 'me', 'Hello', 2, X'5B5D', 100, 90, 1, X'06');
INSERT INTO postFiles VALUES ('post', 'image.jpg');
INSERT INTO comments VALUES ('comment', 'post', 'peer', 'Hi', 99, 1, X'07');
INSERT INTO likes VALUES ('post', 'peer', 1, 2, 1, X'08');
INSERT INTO deletions VALUES ('post', 'gone', 'me', 80, 1, 1, X'09');
