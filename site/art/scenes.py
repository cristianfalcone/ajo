"""Where each painting's moving parts are, in the pixels of its original PNG.

actors   claimed in order; each is a polygon, a stroke (polyline, radius), a disc
         (center, radius) or boxes [(x, y, half size)]. The ground keeps the rest.
sky      above this line, every stray halo pixel joins its nearest actor.
reveal   moving actors over opaque paint: the paint behind them is filled in.
remove   actors painted but not wanted: filled in, never published and left out of the poster.
fade     layers that fade along their field (a string, with distance).
ring     a wheel rim the spokes meet: mended from the rim a fraction of a turn away.
static   actors that never move (they glow or twinkle): the ground keeps its paint under them.
sprite   an actor drawn from a strip of frames: its painted self first, then a sheet aligned by the eye.
fields   per layer (the ground or an actor): sway (grass rooted on a ground
         line), follow (a string pinned where its line ends), along (a hanging
         part, 0 at its root), swash (water), glint, lights (lamp regions).
"""

SCENES = {
    'ajo': {
        'source': 'originals/vignette-ajo.png',
        'crop': (70, 120, 1170, 1180),  # room for the kite to rise and the tail to swing
        'width': 880,
        'actors': {
            'kite': ('polygon', [(584, 168), (1022, 254), (1024, 292), (862, 586), (846, 600), (830, 598), (818, 587),
                                 (642, 514), (636, 528), (604, 530), (598, 505), (600, 470), (596, 300), (584, 190)]),
            'tail': ('polygon', [(800, 586), (870, 580), (1000, 640), (1135, 720), (1145, 905), (975, 915), (960, 860), (800, 700)]),
            # traced centerline, from the knot to where it enters the grass
            'string': ('stroke', [(619, 525), (609, 546), (604, 566), (599, 586), (594, 606), (587, 626), (578, 646),
                                  (569, 666), (559, 686), (547, 706), (534, 726), (521, 745)], 9),
            'stars': ('boxes', [(506, 276, 50), (993, 516, 40)]),
        },
        'sky': [(0, 685), (780, 685), (800, 720), (950, 935), (1254, 935)],
        'fields': {
            'string': {'follow': [(619, 525), (609, 546), (604, 566), (599, 586), (594, 606), (587, 626), (578, 646),
                                  (569, 666), (559, 686), (547, 706), (534, 726), (521, 745)]},
            'tail': {'along': [(838, 577), (847, 595), (862, 622), (915, 675), (960, 700), (999, 711), (1050, 730),
                               (1080, 760), (1090, 800), (1084, 840), (1040, 872), (1007, 885)]},
            'ground': {
                'sway': {
                    'ground_line': [(130, 1000), (200, 975), (250, 962), (300, 952), (340, 935), (380, 905), (420, 880),
                                    (470, 875), (500, 880), (550, 895), (600, 910), (650, 925), (700, 940), (750, 955), (800, 968)],
                    'dead_zone': 25, 'blade': 150,
                    # the lower string runs taut through the grass
                    'still': [('stroke', [(521, 745), (500, 766), (478, 790), (440, 825), (400, 858), (352, 895)], 10)],
                },
                'swash': {'water': ('polygon', [(470, 1060), (485, 1040), (560, 1025), (640, 1008), (715, 995), (790, 972), (880, 966),
                                                (1000, 962), (1130, 965), (1150, 1160), (470, 1160)]), 'shore': 30},
                'glint': True,
            },
        },
    },
    'server': {
        'source': 'originals/vignette-server.png',
        'crop': (150, 185, 1100, 1110),
        'width': 880,
        'actors': {
            # the beam fans out from the lantern glass, above the gallery railing
            'beam': ('polygon', [(683, 338), (683, 394), (725, 398), (800, 425), (1100, 505), (1100, 255)]),
            'lamp': ('polygon', [(562, 322), (683, 322), (683, 418), (562, 418)]),
            'stars': ('boxes', [(515, 285, 32), (848, 540, 30)]),
        },
        'static': ['lamp'],
        'fields': {
            'lamp': {'lights': [('polygon', [(562, 322), (683, 322), (683, 418), (562, 418)])]},
            'ground': {
                'lights': [('polygon', [(598, 478), (716, 478), (722, 748), (598, 748)])],  # the rack's status lights
                'sway': {
                    'ground_line': [(400, 812), (470, 818), (520, 838), (580, 846), (640, 866), (700, 872), (760, 900), (810, 906)],
                    'dead_zone': 12, 'blade': 85,
                    'only': [('polygon', [(405, 715), (525, 715), (560, 780), (615, 770), (650, 800), (735, 795), (815, 825),
                                          (815, 912), (395, 830)])],
                },
                'swash': {'water': ('polygon', [(160, 945), (250, 930), (330, 945), (420, 948), (520, 965), (620, 968), (700, 955),
                                                (790, 935), (880, 915), (975, 925), (1000, 1110), (150, 1110)]), 'shore': 18},
                'glint': True,
            },
        },
    },
    'engine': {
        'source': 'originals/vignette-engine.png',
        'crop': (70, 190, 1190, 1180),
        'width': 880,
        # The flywheel's rim stays (a turning ring looks still) while its spokes turn in the plane
        # the rim is drawn in (fitted: center, radii, tilt). Spokes hidden behind the axle, the leg
        # and the pinion are completed. The paint behind moving parts is filled in.
        'actors': {
            'pinion': {'shape': ('minus', ('ellipse', (484.5, 781.4), (49, 58)), [('ellipse', (475, 786), (24, 28))]), 'paint': 'brass'},
            'front': ('minus', ('union', [('ellipse', (416, 746), (32, 47)), ('ellipse', (371, 752), (25, 30)),
                                          ('polygon', [(371, 722), (416, 699), (416, 793), (371, 782)]),
                                          ('polygon', [(382, 772), (412, 772), (419, 864), (377, 864)]),
                                          ('ellipse', (475, 786), (24, 28))]), [('ring', (484.5, 781.4), (49, 58), (24, 28))]),
            # against the sky a spoke takes everything in its strip; over the machine, only its metal
            'spokes': {'shape': ('spokes', (415, 745.3), (103.4, 125.9), 13.3, [124, 167, 212, 267, 314], 0.11, 0.3, 0.9),
                       'paint': 'brass', 'metal': ('polygon', [(436, 600), (530, 600), (530, 760), (425, 760)])},
            # the top spoke is painted whole; turned in the wheel's plane it completes the others
            'hidden-spokes': {'complete': {'of': 'spokes', 'wheel': ((415, 745.3), (103.4, 125.9), 13.3), 'template': 267,
                                           'half': 0.11, 'radii': (0.3, 0.9), 'angles': [167, 356.5, 39, 81.5]}},
        },
        'reveal': ['spokes', 'pinion'],
        'static': ['front'],
        # where spokes met the rim, the rim a sixteenth of a turn away (between spokes) takes their place,
        # always borrowed from rim seen against the sky (to the upper right it passes behind the machine)
        'ring': {'wheel': ((415, 745.3), (103.4, 125.9), 13.3), 'radii': (0.76, 1.02),
                 'joints': [(124, 22.5), (167, 22.5), (212, 22.5), (267, -22.5)]},
        'fields': {
            'spokes': {'metal': [('ellipse', (415, 745), (104, 126))]},
            'pinion': {'metal': [('ellipse', (484.5, 781.4), (49, 58))]},
            'front': {'metal': [('polygon', [(300, 600), (500, 600), (500, 900), (300, 900)])]},
            'ground': {
                'metal': [('polygon', [(290, 380), (830, 380), (830, 620), (560, 620), (560, 905), (290, 905)])],
                'swash': {'water': ('polygon', [(530, 1060), (600, 1000), (680, 975), (760, 965), (860, 955), (960, 960),
                                                (1060, 985), (1110, 1060), (1060, 1170), (560, 1170)]), 'shore': 22},
                'glint': True,
            },
        },
    },
    'kit': {
        'source': 'originals/vignette-kit.png',
        'crop': (30, 330, 1235, 1045),
        'width': 880,
        'actors': {
            'flag': ('polygon', [(1046, 404), (1196, 424), (1196, 478), (1046, 472)]),
            'boat': ('polygon', [(852, 792), (1078, 784), (1080, 872), (856, 872)]),
            'rope': ('stroke', [(868, 803), (850, 792), (825, 776), (800, 757), (775, 735)], 7),
            # the painted gull, and a sheet of the same gull in flight (0.19 of its size, matched eye to feet and tail)
            'gull': {'shape': ('polygon', [(140, 636), (190, 636), (190, 677), (140, 677)]),
                     'sprite': {'sheet': 'originals/gull-frames.png', 'scale': 0.19, 'eye': (175.3, 645.7)}},
            # the live-update signal: a bulb whose arcs pulse outward
            'signal': ('polygon', [(935, 565), (1045, 565), (1045, 650), (935, 650)]),
        },
        'reveal': ['boat', 'rope', 'gull'],
        'static': ['signal'],
        'fields': {
            'flag': {'along': [(1050, 437), (1090, 438), (1120, 446), (1150, 453), (1188, 441)]},
            'rope': {'follow': [(868, 803), (850, 792), (825, 776), (800, 757), (775, 735)]},
            'signal': {'lights': [('polygon', [(935, 565), (1045, 565), (1045, 650), (935, 650)])]},
            'ground': {
                # lanterns, and their reflections in the water below
                'lights': [('boxes', [(212, 598, 26), (500, 665, 24), (660, 580, 22), (753, 600, 26), (742, 668, 24), (910, 668, 24), (1100, 668, 24)]), ('polygon', [(40, 800), (1225, 800), (1225, 1045), (40, 1045)])],
                'wobble': ('polygon', [(40, 790), (1225, 790), (1225, 1045), (40, 1045)]),
            },
        },
    },
    'hero-gull': {'strip': {'sheet': 'originals/gull-frames.png', 'height': 200}},
    # The home page's scene: separate paintings the page composes and the code animates.
    'hero-sea': {
        'source': 'originals/hero-sea.png',
        'width': 2172,
        'horizon': 0.035,
        'fields': {'ground': {'wobble': ('polygon', [(0, 0), (2172, 0), (2172, 724), (0, 724)]), 'glint': True}},
    },
    'hero-pier': {
        'source': 'originals/hero-pier.png',
        'width': 1774,
        'actors': {
            # a gull was painted on the first post; the living one replaces it
            'painted-gull': ('polygon', [(172, 398), (262, 398), (262, 468), (172, 468)]),
            'flag': ('polygon', [(1484, 122), (1704, 148), (1704, 188), (1562, 218), (1484, 218)]),
            'signal': ('polygon', [(1320, 350), (1440, 350), (1440, 430), (1320, 430)]),
        },
        'remove': ['painted-gull'],
        'static': ['signal'],
        'fields': {
            'flag': {'along': [(1488, 170), (1540, 168), (1600, 175), (1650, 172), (1698, 165)]},
            'signal': {'lights': [('polygon', [(1320, 350), (1440, 350), (1440, 430), (1320, 430)])]},
            'ground': {
                # the lanterns, and their reflections in the water below
                'lights': [('boxes', [(283, 372, 30), (697, 362, 28), (899, 334, 24), (1040, 365, 28), (705, 490, 28), (1040, 482, 28), (1293, 490, 28), (1563, 490, 28)]), ('polygon', [(170, 690), (1600, 690), (1600, 887), (170, 887)])],
                'wobble': ('polygon', [(170, 668), (1610, 668), (1610, 887), (170, 887)]),
            },
        },
    },
    'hero-headland': {
        'source': 'originals/hero-headland.png',
        'width': 1536,
        'fields': {'ground': {'lights': [('polygon', [(1150, 150), (1252, 150), (1252, 218), (1150, 218)]),
                                          ('polygon', [(1150, 240), (1252, 240), (1252, 520), (1150, 520)])]}},
    },
    'hero-kite': {
        'source': 'originals/hero-kite.png',
        'width': 1024,
        'actors': {
            'kite': ('polygon', [(600, 55), (960, 120), (912, 362), (744, 392), (726, 392), (600, 305)]),
            'tail': ('polygon', [(734, 384), (830, 395), (1020, 690), (1022, 790), (985, 872), (925, 840), (752, 470)]),
            # traced centerline of the string, from the bridle knot to where it leaves the picture
            'string': ('stroke', [(732, 386), (716.5, 466), (696.5, 546), (674.5, 626), (649, 705), (619.5, 785), (585.5, 865),
                                   (547, 945), (504, 1025), (456, 1105), (399.5, 1185), (333.5, 1265), (253, 1345), (155, 1425), (29.5, 1503)], 7),
        },
        # the string is drawn by the code, from the dune in the foreground up to the knot
        'remove': ['string'],
        'fields': {
            'tail': {'along': [(738, 386), (780, 435), (820, 505), (862, 562), (910, 622), (948, 690), (975, 768), (962, 850)]},
        },
    },
    'hero-bottle': {'source': 'originals/hero-bottle.png', 'width': 900},
    # the moon and the sun hang in CSS, behind the painted sea: posters only
    'hero-moon': {'source': 'originals/hero-moon.png', 'width': 400, 'still': True},
    'hero-sun': {'source': 'originals/hero-sun.png', 'width': 400, 'still': True},
    # foreground grass, out of focus: blurred once, then swaying from its roots
    'hero-grass-left': {
        'source': 'originals/hero-grass-left.png', 'width': 512, 'blur': 14,
        'fields': {'ground': {'sway': {'ground_line': [(0, 1536), (1024, 1536)], 'dead_zone': 30, 'blade': 1350}}},
    },
    'hero-grass-right': {
        'source': 'originals/hero-grass-right.png', 'width': 512, 'blur': 14,
        'fields': {'ground': {'sway': {'ground_line': [(0, 1536), (1024, 1536)], 'dead_zone': 30, 'blade': 1100}}},
    },
    # the dune in the foreground, painted; sheared so its crest rises gently, its tufts in the wind
    'hero-dune': {
        'source': 'originals/hero-dune.png', 'width': 2172, 'solid': True, 'shear': 0.126,
        'fields': {'ground': {'sway': {'ground_line': 'crest', 'dead_zone': 3, 'blade': 42}}},
    },
    # still paintings, framed as they are published
    # paintings that do not move, cut only to be framed like their day versions
    'cloves': {'source': 'originals/vignette-cloves.png', 'crop': (75, 228, 1178, 1042), 'width': 880, 'still': True},
    'path': {'source': 'originals/path-docs.png', 'crop': (16, 218, 1529, 1024), 'width': 1400, 'still': True},
}
