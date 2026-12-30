fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'gem_robbery'
author 'GoPostal / GEM Dev'
description 'GTA 6-inspired business robbery system across all 9 vanilla 24/7 Supermarkets: SQL 2-4h IRL lockdowns, dynamic map blips, alarm panels, CCTV & DVR wipe, locked staff doors, animated safes, registers, and living NPCs'
version '1.2.0'

ui_page 'html/index.html'

files {
    'html/index.html',
}

dependencies {
    'gem_interaction',
    'gem_police',
}

shared_scripts {
    'config.lua',
}

server_scripts {
    'server/main.lua',
}

client_scripts {
    'client/main.lua',
}
