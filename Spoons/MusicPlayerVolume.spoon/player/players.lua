local list = {
    {
        id = "music",
        name = "Music",
        bundleID = "com.apple.Music",
        notifications = {
            "com.apple.Music.playerInfo",
            "com.apple.iTunes.playerInfo",
        },
    },
    {
        id = "spotify",
        name = "Spotify",
        bundleID = "com.spotify.client",
        notifications = {
            "com.spotify.client.PlaybackStateChanged",
        },
    },
}

local byID = {}
local byBundleID = {}
local byNotification = {}

for index, player in ipairs(list) do
    player.order = index
    byID[player.id] = player
    byBundleID[player.bundleID] = player
    for _, notificationName in ipairs(player.notifications) do
        byNotification[notificationName] = player
    end
end

return {
    list = list,
    byID = byID,
    byBundleID = byBundleID,
    byNotification = byNotification,
}
