Package:describe(function(s)
  s.name        = 'Shadow'
  s.version     = '1.0.0'
  s.date        = '2026-11-30'
  s.summary     = 'User interface primitives drawn with pixel shaders.'
  s.description = 'Draws rounded boxes, lines, circles, rings and sectors with borders, drop and inset '..
                  'shadows, glows, scanlines, textures and blurred backgrounds where the shape takes them, '..
                  'and SVG images with glows, shadows and scanlines, with pixel shaders that travel to the '..
                  'clients inside a Lua file.'
  s.authors     = { 'TeslaCloud Studios', 'Luna Fox' }
  s.email       = 'support@teslacloud.net'
  s.global      = 'Shadow'
  s.cl_files    = {
    'lib/cl_shadow.lua',
    'lib/cl_shaders.lua',
    'lib/cl_blur.lua',
    'lib/cl_circle.lua',
    'lib/cl_svg_parser.lua',
    'lib/cl_svg.lua',
    'lib/cl_logo.lua'
  }
  s.website     = 'https://teslacloud.net'
  s.license     = 'MIT'
end)
