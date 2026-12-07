// EXPERIMENT ONLY — not part of the production build.
// Interactive 3D Boeing 787-inspired airplane with an exploded "spare parts" viewer.
import * as THREE from 'three';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';

(function () {
    'use strict';

    var sections = Array.prototype.slice.call(document.querySelectorAll('main section'));
    if (sections.length < 3) return;

    var reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    var DUST_COUNT = 180;

    function style(el, rules) {
        Object.keys(rules).forEach(function (key) { el.style.setProperty(key, rules[key]); });
    }

    // ---------- canvas ----------
    var canvas = document.createElement('canvas');
    canvas.id = 'three-scroll-plane';
    canvas.setAttribute('aria-hidden', 'true');
    style(canvas, {
        'position': 'fixed', 'inset': '0', 'width': '100%', 'height': '100%',
        'pointer-events': 'none', 'z-index': '50', 'opacity': '0.7'
    });
    document.body.appendChild(canvas);

    // ---------- local viewer UI ----------
    var uiStyle = document.createElement('style');
    uiStyle.id = 'three-plane-ui-style';
    uiStyle.textContent = [
        '#three-plane-controls { position:fixed; right:1rem; bottom:1rem; z-index:53; display:flex; gap:.4rem; padding:.4rem; border:1px solid rgba(197,163,90,.65); border-radius:10px; background:rgba(2,6,23,.82); backdrop-filter:blur(8px); font:600 11px/1 system-ui,sans-serif; letter-spacing:.06em; }',
        '#three-plane-controls button { appearance:none; border:1px solid rgba(197,163,90,.35); border-radius:6px; background:transparent; color:#D4B978; padding:.45rem .65rem; cursor:pointer; letter-spacing:inherit; }',
        '#three-plane-controls button:hover { border-color:#D4B978; color:#F0DCA8; }',
        '#three-plane-controls button[aria-pressed="true"] { background:rgba(197,163,90,.18); border-color:#D4B978; color:#FFF1CC; }',
        '#three-plane-controls button:focus-visible { outline:2px solid #D4B978; outline-offset:2px; }',
        '.three-plane-label { position:absolute; top:0; left:0; padding:.2rem .4rem; border:1px solid rgba(197,163,90,.55); border-radius:4px; background:rgba(2,6,23,.8); color:#F0DCA8; font:600 9px/1.2 system-ui,sans-serif; letter-spacing:.12em; white-space:nowrap; pointer-events:auto; cursor:pointer; }',
        '.three-plane-label.force { border-color:rgba(212,185,120,.8); color:#FFF1CC; }',
        '.three-plane-label.internal { border-color:#D4B978; background:rgba(20,12,2,.92); color:#FFF1CC; box-shadow:0 0 8px rgba(197,163,90,.35); }',
        '#three-plane-info { position:fixed; left:1rem; bottom:1rem; z-index:53; width:min(320px,calc(100vw - 2rem)); padding:.75rem .9rem; border:1px solid rgba(197,163,90,.65); border-radius:10px; background:rgba(2,6,23,.9); color:#E8DFC8; font:12px/1.5 system-ui,sans-serif; backdrop-filter:blur(8px); }',
        '#three-plane-info h3 { margin:0 0 .35rem; color:#F0DCA8; font-size:11px; letter-spacing:.14em; }',
        '#three-plane-info p { margin:0; }',
        '#three-plane-info button { position:absolute; top:.35rem; right:.5rem; border:0; background:transparent; color:#D4B978; font-size:16px; line-height:1; cursor:pointer; }'
    ].join('\n');
    document.head.appendChild(uiStyle);

    var controls = document.createElement('div');
    controls.id = 'three-plane-controls';
    controls.setAttribute('role', 'group');
    controls.setAttribute('aria-label', 'Airplane 3D viewer controls');
    controls.innerHTML = [
        '<button type="button" data-mode="flight" aria-pressed="true">FLIGHT</button>',
        '<button type="button" data-mode="parts" aria-pressed="false">PARTS VIEW</button>',
        '<button type="button" data-action="explain" aria-pressed="false">SYSTEMS</button>',
        '<button type="button" data-action="rotate" aria-pressed="true">AUTO-ROTATE</button>'
    ].join('');
    document.body.appendChild(controls);

    var labelsLayer = document.createElement('div');
    labelsLayer.id = 'three-plane-labels';
    labelsLayer.setAttribute('aria-hidden', 'true');
    style(labelsLayer, {
        'position': 'fixed', 'inset': '0', 'z-index': '51',
        'pointer-events': 'none', 'overflow': 'hidden'
    });
    document.body.appendChild(labelsLayer);

    var infoPanel = document.createElement('div');
    infoPanel.id = 'three-plane-info';
    infoPanel.setAttribute('role', 'status');
    infoPanel.innerHTML = '<button type="button" aria-label="Close information">&times;</button><h3></h3><p></p>';
    style(infoPanel, { 'display': 'none' });
    document.body.appendChild(infoPanel);

    var WING_INFO = 'The wing is the main lifting surface. Its curved airfoil and angle of attack make air move faster over the top, lowering pressure, while the wing pushes air downward. Sweep and raked tips reduce drag at high speed. Flaps extend for more lift at takeoff and landing; ailerons near the tips roll the aircraft.';
    var ENGINE_INFO = 'A high-bypass turbofan pulls air in with a large front fan. Most of that air flows around the core through the bypass duct; the rest is compressed, mixed with fuel and burned. The hot gases spin a turbine, and the combined exhaust and bypass air produce thrust. Click the engine label to open the cutaway and explore inside.';
    var TAILPLANE_INFO = 'The horizontal tail provides pitch stability. Elevators on its trailing edge move up or down to raise or lower the nose, keeping the aircraft balanced around its centre of gravity.';

    var INFO = {
        'HOW IT FLIES': 'Four forces act on every flight. Thrust from the turbofans pushes the aircraft forward; air flowing over the swept wings creates lift; drag resists motion; and weight pulls down. In level cruise, lift balances weight and thrust balances drag. Use SYSTEMS to see these forces and the airflow around the aircraft.',
        'FUSELAGE': 'The pressurized fuselage is the main body. It carries passengers and cargo, houses systems and avionics, and ties the wings and tail into one structure. Its smooth, rounded shape keeps drag low while a strong internal frame withstands the pressure difference at cruise altitude.',
        'NOSE + COCKPIT': 'The shaped nose parts the airflow cleanly and reduces drag. The flight deck holds the controls, instruments and sensors the pilots use to fly and navigate, with large windows for visibility during takeoff and landing.',
        'TAIL CONE': 'The tapered tail cone smooths the airflow leaving the body to reduce drag. It also houses the auxiliary power unit (APU), a small turbine that supplies electricity and bleed air on the ground and in emergencies.',
        'R WING': WING_INFO,
        'L WING': WING_INFO,
        'R ENGINE': ENGINE_INFO,
        'L ENGINE': ENGINE_INFO,
        'R TAILPLANE': TAILPLANE_INFO,
        'L TAILPLANE': TAILPLANE_INFO,
        'VERTICAL FIN': 'The vertical stabilizer resists yaw, keeping the nose pointed straight. The rudder on its trailing edge steers left or right in flight and helps counter crosswinds and engine failures.',
        'ENGINE CUTAWAY': 'You are looking inside the turbofan. Air enters at the fan, then splits between the bypass duct and the engine core before leaving through the nozzle. Click any internal label to learn what that part does. Press Esc to close the cutaway.',
        'FAN': 'The large front fan draws in most of the air that passes through the engine. Its wide blades move a huge volume of air relatively slowly, which is what makes a high-bypass turbofan quiet and fuel-efficient. The fan also pulls air into the core.',
        'BYPASS DUCT': 'Around 80–90% of the incoming air bypasses the core and flows through this outer duct. It is accelerated by the fan and exits at high speed, producing most of the thrust while also cooling and muffling the hot core.',
        'COMPRESSOR': 'Rows of rotating compressor blades squeeze the air that enters the core, raising its pressure and temperature before combustion. Higher pressure means fuel burns more effectively and the engine produces more power.',
        'COMBUSTOR': 'In the combustor, fuel is sprayed into the compressed air and ignited. The controlled burn releases a large amount of energy as hot, high-pressure gas, ready to drive the turbine and produce thrust.',
        'TURBINE': 'The hot expanding gases rush through the turbine and spin its blades. The turbine extracts energy from the gas to drive the fan and compressor at the front via the shaft — the engine powers itself.',
        'SHAFT': 'The shaft connects the turbine to the fan and compressor. It transmits the rotational power captured from the hot exhaust gases back to the front of the engine so the cycle can continue.',
        'NOZZLE': 'The exhaust nozzle accelerates the remaining gases rearward. The reaction to this fast-moving exhaust, together with the bypass air, pushes the aircraft forward — this is thrust.',
        'LIFT': 'Lift is the upward aerodynamic force. The wing turns air downward; by Newton’s third law the air pushes the wing upward. Lower pressure over the curved upper surface adds to this effect. In level flight, lift equals weight.',
        'WEIGHT': 'Weight is gravity pulling the aircraft downward. Lift must equal weight to hold altitude; when lift is greater the aircraft climbs, and when it is less the aircraft descends.',
        'THRUST': 'Thrust is the forward force from the engines. Accelerating air backward creates an equal and opposite reaction that pushes the aircraft forward. In level cruise, thrust balances drag.',
        'DRAG': 'Drag is air resistance. Skin friction and the pressure needed to push the aircraft through the air slow it down. A streamlined fuselage, swept wings and smooth surfaces all reduce drag.'
    };

    function showInfo(title) {
        var body = INFO[title];
        if (!body) return;
        infoPanel.querySelector('h3').textContent = title;
        infoPanel.querySelector('p').textContent = body;
        infoPanel.style.display = 'block';
    }

    infoPanel.querySelector('button').addEventListener('click', function () {
        infoPanel.style.display = 'none';
    });

    var renderer;
    try {
        renderer = new THREE.WebGLRenderer({
            canvas: canvas, alpha: true, antialias: true,
            powerPreference: 'high-performance'
        });
    } catch (e) {
        canvas.remove();
        controls.remove();
        labelsLayer.remove();
        uiStyle.remove();
        return;
    }
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    renderer.outputColorSpace = THREE.SRGBColorSpace;
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = 1.2;

    // ---------- scene / camera ----------
    var scene = new THREE.Scene();
    var pmrem = new THREE.PMREMGenerator(renderer);
    var envRT = pmrem.fromScene(new RoomEnvironment(), 0.04);
    scene.environment = envRT.texture;

    var camera = new THREE.PerspectiveCamera(42, 1, 0.1, 60);
    camera.position.set(0, 0, 7);

    // ---------- lighting ----------
    scene.add(new THREE.HemisphereLight(0xFFF4DC, 0x0F172A, 1.6));

    var keyLight = new THREE.DirectionalLight(0xFFFFFF, 2.6);
    keyLight.position.set(3, 4, 5);
    scene.add(keyLight);

    var rimLight = new THREE.DirectionalLight(0xD4B978, 1.5);
    rimLight.position.set(-4, -2, -3);
    scene.add(rimLight);

    var followLight = new THREE.PointLight(0xE8CE93, 14, 14, 2);
    scene.add(followLight);

    // ---------- disposables / parts ----------
    var disposables = [];
    function track(resource) {
        if (disposables.indexOf(resource) === -1) disposables.push(resource);
        return resource;
    }

    var group = new THREE.Group();
    scene.add(group);

    var airplane = new THREE.Group();
    group.add(airplane);

    var parts = [];
    var labels = [];
    var cutawayEngine = null;
    var cutawayMix = 0;

    function createPart(name, explode) {
        var part = new THREE.Group();
        part.name = name;
        part.userData.explode = new THREE.Vector3(explode[0], explode[1], explode[2]);
        airplane.add(part);
        parts.push(part);
        return part;
    }

    function addLabel(text, part, localPosition, kind, engine) {
        var anchor = new THREE.Object3D();
        anchor.position.set(localPosition[0], localPosition[1], localPosition[2]);
        part.add(anchor);

        var el = document.createElement('span');
        el.className = 'three-plane-label' +
            (kind === 'force' ? ' force' : '') +
            (kind === 'internal' ? ' internal' : '');
        el.textContent = text;
        style(el, { 'opacity': '0', 'visibility': 'hidden' });
        el.addEventListener('click', function (e) {
            e.stopPropagation();
            staticRendered = false;
            if (text === 'R ENGINE' || text === 'L ENGINE') {
                toggleCutaway(text.charAt(0));
            } else {
                showInfo(text);
            }
            frame();
        });
        labelsLayer.appendChild(el);
        labels.push({ el: el, obj: anchor, kind: kind || 'part', engine: engine || null });
    }

    var fuselagePart = createPart('Fuselage', [0, 0, 0]);
    var nosePart = createPart('Nose + cockpit', [0, 0.95, 0]);
    var tailConePart = createPart('Tail cone', [0, -0.95, 0]);
    var rightWingPart = createPart('Right wing', [2.0, 0, 0]);
    var leftWingPart = createPart('Left wing', [-2.0, 0, 0]);
    var rightTailPart = createPart('Right tailplane', [1.0, -0.85, 0]);
    var leftTailPart = createPart('Left tailplane', [-1.0, -0.85, 0]);
    var finPart = createPart('Vertical stabilizer', [0, -1.3, 0.7]);
    var rightEnginePart = createPart('Right engine', [1.45, -0.5, -0.9]);
    var leftEnginePart = createPart('Left engine', [-1.45, -0.5, -0.9]);

    // ---------- materials ----------
    var goldMaterial = track(new THREE.MeshPhysicalMaterial({
        color: 0xC5A35A,
        metalness: 0.82,
        roughness: 0.27,
        clearcoat: 0.55,
        clearcoatRoughness: 0.2,
        envMapIntensity: 1.4,
        side: THREE.DoubleSide
    }));

    var paleMaterial = track(new THREE.MeshPhysicalMaterial({
        color: 0xE8CE93,
        metalness: 0.62,
        roughness: 0.3,
        envMapIntensity: 1.25,
        emissive: 0x6B4E1F,
        emissiveIntensity: 0.16,
        side: THREE.DoubleSide
    }));

    var fuselageMaterial = track(new THREE.MeshPhysicalMaterial({
        color: 0xF5EFE2,
        metalness: 0.22,
        roughness: 0.34,
        clearcoat: 0.85,
        clearcoatRoughness: 0.18,
        envMapIntensity: 1.15,
        side: THREE.DoubleSide
    }));

    var darkMaterial = track(new THREE.MeshStandardMaterial({
        color: 0x0F172A,
        metalness: 0.28,
        roughness: 0.4,
        side: THREE.DoubleSide
    }));

    var windowMaterial = track(new THREE.MeshStandardMaterial({
        color: 0x0B1220,
        metalness: 0.18,
        roughness: 0.2
    }));

    var edgeMaterial = track(new THREE.LineBasicMaterial({
        color: 0xF7E7BD,
        transparent: true,
        opacity: 0.3
    }));

    var panelLineMaterial = track(new THREE.LineBasicMaterial({
        color: 0x6B4E1F,
        transparent: true,
        opacity: 0.65
    }));

    function addMesh(geometry, material, position, rotation, scale, parent) {
        var mesh = new THREE.Mesh(track(geometry), material);
        if (position) mesh.position.set(position[0], position[1], position[2]);
        if (rotation) mesh.rotation.set(rotation[0], rotation[1], rotation[2]);
        if (scale) mesh.scale.set(scale[0], scale[1], scale[2]);
        (parent || airplane).add(mesh);
        return mesh;
    }

    function addEdges(mesh, material) {
        var edges = new THREE.LineSegments(
            track(new THREE.EdgesGeometry(mesh.geometry, 24)), material || edgeMaterial);
        edges.position.copy(mesh.position);
        edges.rotation.copy(mesh.rotation);
        edges.scale.copy(mesh.scale);
        mesh.parent.add(edges);
    }

    function shapeGeometry(points, depth) {
        var shape = new THREE.Shape();
        shape.moveTo(points[0][0], points[0][1]);
        for (var i = 1; i < points.length; i++) shape.lineTo(points[i][0], points[i][1]);
        shape.closePath();
        var geometry = new THREE.ExtrudeGeometry(shape, {
            depth: depth,
            steps: 1,
            bevelEnabled: true,
            bevelSize: 0.014,
            bevelThickness: 0.014,
            bevelSegments: 1
        });
        geometry.translate(0, 0, -depth / 2);
        return geometry;
    }

    function addPanelLine(points, rotation, scale, parent) {
        var vertices = points.map(function (p) { return new THREE.Vector3(p[0], p[1], 0.036); });
        var geometry = track(new THREE.BufferGeometry().setFromPoints(vertices));
        var line = new THREE.Line(geometry, panelLineMaterial);
        if (rotation) line.rotation.set(rotation[0], rotation[1], rotation[2]);
        if (scale) line.scale.set(scale[0], scale[1], scale[2]);
        parent.add(line);
        return line;
    }

    function latheProfile(pairs) {
        return pairs.map(function (p) { return new THREE.Vector2(p[0], p[1]); });
    }

    // ---------- 3D aircraft geometry ----------
    // Smooth 787-style fuselage: pointed nose, constant cabin section, tapered tail.
    var bodyProfile = latheProfile([
        [0.015, -1.86], [0.07, -1.7], [0.115, -1.45], [0.14, -1.15],
        [0.15, -0.7], [0.152, 0.2], [0.15, 0.75], [0.142, 1.05],
        [0.125, 1.3], [0.095, 1.5], [0.06, 1.68], [0.025, 1.8], [0.008, 1.86]
    ]);
    addMesh(new THREE.LatheGeometry(bodyProfile, 40), fuselageMaterial, null, null, null, fuselagePart);

    // Fine gold cheatline on the cabin shoulders.
    var stripeGeometry = new THREE.BoxGeometry(0.012, 1.9, 0.008);
    [-0.128, 0.128].forEach(function (x) {
        addMesh(stripeGeometry, paleMaterial, [x, -0.05, 0.08], null, null, fuselagePart);
    });

    // Cabin windows along both sides.
    var cabinWindowGeometry = new THREE.SphereGeometry(0.018, 8, 6);
    for (var wy = -0.85; wy <= 0.86; wy += 0.16) {
        [-0.146, 0.146].forEach(function (x) {
            addMesh(cabinWindowGeometry, windowMaterial, [x, wy, 0.02], null, [1, 1.15, 0.45], fuselagePart);
        });
    }

    // Nose cap and flight-deck glazing.
    var noseCap = addMesh(new THREE.SphereGeometry(0.05, 16, 12), paleMaterial,
        [0, 1.85, 0], null, [1, 1.3, 1], nosePart);
    var cockpitWindowGeometry = new THREE.SphereGeometry(0.055, 12, 8);
    [
        [-0.075, 1.02, 0.12, 1, 1.4],
        [0.075, 1.02, 0.12, 1, 1.4],
        [-0.045, 1.16, 0.1, 0.7, 0.8],
        [0.045, 1.16, 0.1, 0.7, 0.8]
    ].forEach(function (w) {
        addMesh(cockpitWindowGeometry, windowMaterial, [w[0], w[1], w[2]], null, [w[3], w[4], 0.5], nosePart);
    });

    // APU / tail cone tip.
    var tailCone = addMesh(new THREE.ConeGeometry(0.075, 0.2, 20), goldMaterial,
        [0, -1.9, 0], [0, 0, Math.PI], null, tailConePart);

    // Raked, swept wings with flap/aileron panel lines.
    var wingGeometry = shapeGeometry([
        [0.12, 0.46], [0.95, 0.12], [2.02, -0.38], [2.35, -0.64],
        [2.37, -0.72], [1.95, -0.52], [1.1, -0.28], [0.12, -0.1]
    ], 0.05);
    var rightWingRotation = [0, -0.07, 0];
    var leftWingRotation = [0, 0.07, 0];
    var rightWing = addMesh(wingGeometry, goldMaterial, null, rightWingRotation, null, rightWingPart);
    var leftWing = addMesh(wingGeometry, goldMaterial, null, leftWingRotation, [-1, 1, 1], leftWingPart);
    var wingPanelPoints = [[0.34, -0.02], [1.05, -0.22], [1.9, -0.47], [2.3, -0.66]];
    addPanelLine(wingPanelPoints, rightWingRotation, null, rightWingPart);
    addPanelLine(wingPanelPoints, leftWingRotation, [-1, 1, 1], leftWingPart);

    // Swept tailplane and vertical fin.
    var tailGeometry = shapeGeometry([
        [0.08, -1.0], [0.5, -1.18], [0.86, -1.42],
        [0.92, -1.55], [0.55, -1.42], [0.08, -1.22]
    ], 0.045);
    var rightTail = addMesh(tailGeometry, paleMaterial, null, [0, -0.05, 0], null, rightTailPart);
    var leftTail = addMesh(tailGeometry, paleMaterial, null, [0, 0.05, 0], [-1, 1, 1], leftTailPart);

    var fin = addMesh(shapeGeometry([
        [0, -0.95], [0, -1.78], [0.18, -1.72], [0.58, -1.5], [0.64, -1.42], [0.1, -1.05]
    ], 0.05), goldMaterial, [0, 0, 0.02], null, null, finPart);

    // High-bypass turbofans with an interactive cutaway. Selecting an engine fades
    // the outer shell and reveals the fan, bypass duct, compressor, combustor,
    // turbine, shaft and nozzle inside.
    var nacelleProfile = latheProfile([
        [0.11, -0.34], [0.145, -0.3], [0.165, -0.18], [0.17, 0.05],
        [0.16, 0.22], [0.14, 0.3], [0.125, 0.33]
    ]);
    var nacelleGeometry = new THREE.LatheGeometry(nacelleProfile, 28);
    var intakeGeometry = new THREE.CylinderGeometry(0.118, 0.118, 0.025, 24);
    var intakeRingGeometry = new THREE.TorusGeometry(0.135, 0.016, 8, 24);
    var fanBladeGeometry = new THREE.BoxGeometry(0.105, 0.012, 0.016);
    var exhaustGeometry = new THREE.ConeGeometry(0.09, 0.18, 20);
    var pylonGeometry = new THREE.BoxGeometry(0.045, 0.42, 0.05);

    var engineShells = [];
    var engineInternals = [];
    var fans = [];

    var compressorMaterial = track(new THREE.MeshStandardMaterial({
        color: 0xD9C9A4, metalness: 0.85, roughness: 0.3, side: THREE.DoubleSide
    }));
    var combustorMaterial = track(new THREE.MeshStandardMaterial({
        color: 0xC97B32, metalness: 0.4, roughness: 0.45,
        emissive: 0xB14A12, emissiveIntensity: 0.55, side: THREE.DoubleSide
    }));
    var turbineMaterial = track(new THREE.MeshStandardMaterial({
        color: 0x8A6D32, metalness: 0.9, roughness: 0.32, side: THREE.DoubleSide
    }));
    var shaftMaterial = track(new THREE.MeshStandardMaterial({
        color: 0x3A3428, metalness: 0.7, roughness: 0.4
    }));
    var ductMaterial = track(new THREE.MeshStandardMaterial({
        color: 0xC5A35A, metalness: 0.5, roughness: 0.4,
        transparent: true, opacity: 0.32, side: THREE.DoubleSide, depthWrite: false
    }));

    // [label, yOffset, zOffset] relative to the engine centre.
    var cutawayLabelSpecs = [
        ['FAN', [0.36, 0.02]],
        ['BYPASS DUCT', [0.02, 0.17]],
        ['COMPRESSOR', [-0.10, 0.13]],
        ['COMBUSTOR', [-0.26, 0.13]],
        ['TURBINE', [-0.40, 0.13]],
        ['SHAFT', [-0.16, -0.03]],
        ['NOZZLE', [-0.52, 0.07]]
    ];

    [-0.95, 0.95].forEach(function (x) {
        var side = x < 0 ? 'L' : 'R';
        var parent = x < 0 ? leftEnginePart : rightEnginePart;
        var ey = -0.3;
        var ez = -0.16;

        // Outer shell — gets a private material so it can fade independently.
        var shellMaterial = track(paleMaterial.clone());
        shellMaterial.transparent = true;
        shellMaterial.opacity = 1;
        var shellEdgeMaterial = track(edgeMaterial.clone());
        shellEdgeMaterial.transparent = true;
        shellEdgeMaterial.opacity = 1;

        var shellGroup = new THREE.Group();
        parent.add(shellGroup);
        engineShells.push({
            side: side, group: shellGroup,
            material: shellMaterial, edgeMaterial: shellEdgeMaterial
        });

        var nacelle = addMesh(nacelleGeometry, shellMaterial, [x, ey, ez], null, null, shellGroup);
        addEdges(nacelle, shellEdgeMaterial);
        addMesh(intakeGeometry, darkMaterial, [x, ey + 0.325, ez], null, null, shellGroup);
        addMesh(intakeRingGeometry, goldMaterial, [x, ey + 0.335, ez], [-Math.PI / 2, 0, 0], null, shellGroup);
        addMesh(exhaustGeometry, goldMaterial, [x, ey - 0.36, ez], [0, 0, Math.PI], null, shellGroup);
        addMesh(pylonGeometry, goldMaterial, [x, -0.02, -0.05],
            [0, 0, x < 0 ? -0.18 : 0.18], null, shellGroup);

        // Inner components, hidden until the engine is selected.
        var internals = new THREE.Group();
        internals.visible = false;
        parent.add(internals);
        engineInternals.push({ side: side, group: internals });

        addMesh(new THREE.CylinderGeometry(0.125, 0.125, 0.5, 24, 1, true),
            ductMaterial, [x, ey, ez], null, null, internals);

        var fan = new THREE.Group();
        fan.position.set(x, ey + 0.315, ez);
        parent.add(fan);
        fans.push(fan);
        for (var b = 0; b < 16; b++) {
            addMesh(fanBladeGeometry, darkMaterial, [0, 0, 0],
                [0.35, (b / 16) * Math.PI * 2, 0], null, fan);
        }
        addMesh(new THREE.CylinderGeometry(0.05, 0.05, 0.02, 16), goldMaterial,
            [0, 0, 0], [Math.PI / 2, 0, 0], null, fan);

        [0.085, 0.07, 0.058].forEach(function (r, idx) {
            addMesh(new THREE.CylinderGeometry(r, r * 0.85, 0.06, 16),
                compressorMaterial, [x, ey - 0.06 - idx * 0.06, ez], null, null, internals);
        });

        addMesh(new THREE.CylinderGeometry(0.072, 0.072, 0.12, 18),
            combustorMaterial, [x, ey - 0.26, ez], null, null, internals);

        [0.07, 0.082, 0.092].forEach(function (r, idx) {
            addMesh(new THREE.CylinderGeometry(r, r * 0.9, 0.05, 16),
                turbineMaterial, [x, ey - 0.34 - idx * 0.06, ez], null, null, internals);
        });

        addMesh(new THREE.CylinderGeometry(0.016, 0.016, 0.72, 10),
            shaftMaterial, [x, ey - 0.12, ez], null, null, internals);

        addMesh(new THREE.ConeGeometry(0.085, 0.16, 18), goldMaterial,
            [x, ey - 0.52, ez], [0, 0, Math.PI], null, internals);

        cutawayLabelSpecs.forEach(function (spec) {
            addLabel(spec[0], internals,
                [x, ey + spec[1][0], ez + spec[1][1] + 0.12], 'internal', side);
        });
    });

    [tailCone, rightWing, leftWing, rightTail, leftTail, fin].forEach(addEdges);

    // Labels follow each part as it explodes.
    addLabel('FUSELAGE', fuselagePart, [0, -0.2, 0.18]);
    addLabel('NOSE + COCKPIT', nosePart, [0, 1.45, 0.18]);
    addLabel('TAIL CONE', tailConePart, [0, -1.55, 0.18]);
    addLabel('R WING', rightWingPart, [1.55, -0.2, 0.08]);
    addLabel('L WING', leftWingPart, [-1.55, -0.2, 0.08]);
    addLabel('R ENGINE', rightEnginePart, [0.95, -0.3, 0.05]);
    addLabel('L ENGINE', leftEnginePart, [-0.95, -0.3, 0.05]);
    addLabel('R TAILPLANE', rightTailPart, [0.55, -1.3, 0.08]);
    addLabel('L TAILPLANE', leftTailPart, [-0.55, -1.3, 0.08]);
    addLabel('VERTICAL FIN', finPart, [0.25, -1.4, 0.1]);

    // ---------- radial glow ----------
    var glowGeometry = track(new THREE.PlaneGeometry(3.8, 3.4));
    var glowMaterial = track(new THREE.ShaderMaterial({
        uniforms: {
            uColor: { value: new THREE.Color(0xC5A35A) },
            uOpacity: { value: 0.12 }
        },
        vertexShader: [
            'varying vec2 vUv;',
            'void main() {',
            '  vUv = uv;',
            '  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);',
            '}'
        ].join('\n'),
        fragmentShader: [
            'varying vec2 vUv;',
            'uniform vec3 uColor;',
            'uniform float uOpacity;',
            'void main() {',
            '  float d = distance(vUv, vec2(0.5));',
            '  float a = smoothstep(0.5, 0.0, d) * uOpacity;',
            '  gl_FragColor = vec4(uColor, a);',
            '}'
        ].join('\n'),
        transparent: true,
        blending: THREE.NormalBlending,
        depthWrite: false,
        side: THREE.DoubleSide
    }));
    var glow = new THREE.Mesh(glowGeometry, glowMaterial);
    glow.position.z = -0.36;
    group.add(glow);

    // ---------- drifting dust ----------
    var dustPositions = new Float32Array(DUST_COUNT * 3);
    for (var d = 0; d < DUST_COUNT; d++) {
        dustPositions[d * 3] = (Math.random() - 0.5) * 12;
        dustPositions[d * 3 + 1] = (Math.random() - 0.5) * 7;
        dustPositions[d * 3 + 2] = (Math.random() - 0.5) * 6 - 1;
    }
    var dustBasePositions = dustPositions.slice();
    var dustGeometry = track(new THREE.BufferGeometry());
    dustGeometry.setAttribute('position', new THREE.BufferAttribute(dustPositions, 3));
    var dustMaterial = track(new THREE.PointsMaterial({
        color: 0xD4B978, size: 0.026, transparent: true,
        opacity: 0.55, depthWrite: false, blending: THREE.AdditiveBlending
    }));
    var dust = new THREE.Points(dustGeometry, dustMaterial);
    scene.add(dust);

    // ---------- forces + airflow explanation ----------
    var explainMode = false;
    var explainMix = 0;
    var arrows = [];
    var airflowCurves = [];
    var airflowDots = [];

    var forcesGroup = new THREE.Group();
    scene.add(forcesGroup);

    var airflowGroup = new THREE.Group();
    scene.add(airflowGroup);

    function addForceArrow(direction, origin, length, color, label) {
        var dir = new THREE.Vector3(direction[0], direction[1], direction[2]).normalize();
        var arrow = new THREE.ArrowHelper(dir, new THREE.Vector3(origin[0], origin[1], origin[2]),
            length, color, 0.16, 0.09);
        track(arrow.line.geometry);
        track(arrow.line.material);
        track(arrow.cone.geometry);
        track(arrow.cone.material);
        arrow.line.material.transparent = true;
        arrow.cone.material.transparent = true;
        arrow.line.material.opacity = 0;
        arrow.cone.material.opacity = 0;
        forcesGroup.add(arrow);
        arrows.push(arrow);

        var tip = new THREE.Vector3(origin[0], origin[1], origin[2])
            .add(dir.clone().multiplyScalar(length + 0.18));
        addLabel(label, forcesGroup, [tip.x, tip.y, tip.z], 'force');
    }

    addForceArrow([0, 1, 0], [-0.08, 0.2, 0.2], 1.15, 0xD4B978, 'LIFT');
    addForceArrow([0, -1, 0], [-0.08, -0.2, 0.2], 0.95, 0x8A6D32, 'WEIGHT');
    addForceArrow([0, 1, 0], [0.55, -0.05, 0.2], 0.9, 0xF0DCA8, 'THRUST');
    addForceArrow([0, -1, 0], [-0.62, -0.05, 0.2], 0.75, 0x9C7C3C, 'DRAG');

    var airflowLineMaterial = track(new THREE.LineBasicMaterial({
        color: 0xE8CE93, transparent: true, opacity: 0
    }));
    var airflowDotMaterial = track(new THREE.MeshBasicMaterial({
        color: 0xFFF1CC, transparent: true, opacity: 0
    }));
    var airflowDotGeometry = track(new THREE.SphereGeometry(0.025, 8, 6));

    [-1, 1].forEach(function (side) {
        [-0.3, 0, 0.3].forEach(function (spread) {
            var points = [
                new THREE.Vector3(side * 0.25 + spread * 0.3, 1.9, 0.14),
                new THREE.Vector3(side * 0.75 + spread, 0.9, 0.17),
                new THREE.Vector3(side * 1.35 + spread, 0, 0.2),
                new THREE.Vector3(side * 1.95 + spread, -0.7, 0.16),
                new THREE.Vector3(side * 1.15 + spread, -1.8, 0.12)
            ];
            var curve = new THREE.CatmullRomCurve3(points);
            airflowCurves.push(curve);
            var line = new THREE.Line(
                track(new THREE.BufferGeometry().setFromPoints(curve.getPoints(48))),
                airflowLineMaterial
            );
            airflowGroup.add(line);
            for (var d = 0; d < 3; d++) {
                var dot = new THREE.Mesh(airflowDotGeometry, airflowDotMaterial);
                airflowGroup.add(dot);
                airflowDots.push({ mesh: dot, curve: curve, offset: d / 3 + Math.abs(spread) * 0.1 });
            }
        });
    });

    // ---------- viewer interaction ----------
    var partsMode = false;
    var autoRotate = !reduceMotion;
    var modeMix = 0;
    var orbitYaw = 0.5;
    var orbitPitch = -0.25;
    var dragging = false;
    var lastX = 0;
    var lastY = 0;

    function syncModeButtons() {
        staticRendered = false;
        controls.querySelector('[data-mode="flight"]').setAttribute('aria-pressed', String(!partsMode));
        controls.querySelector('[data-mode="parts"]').setAttribute('aria-pressed', String(partsMode));
        canvas.style.pointerEvents = partsMode ? 'auto' : 'none';
        canvas.style.touchAction = partsMode ? 'none' : 'auto';
    }

    function setMode(mode) {
        partsMode = mode === 'parts';
        if (partsMode && explainMode) setExplain(false);
        syncModeButtons();
    }

    function setExplain(on) {
        staticRendered = false;
        explainMode = on;
        controls.querySelector('[data-action="explain"]').setAttribute('aria-pressed', String(on));
        if (on) {
            cutawayEngine = null;
            partsMode = false;
            syncModeButtons();
            showInfo('HOW IT FLIES');
        } else {
            infoPanel.style.display = 'none';
        }
    }

    function toggleCutaway(side) {
        staticRendered = false;
        if (cutawayEngine === side) {
            cutawayEngine = null;
            infoPanel.style.display = 'none';
        } else {
            cutawayEngine = side;
            if (explainMode) setExplain(false);
            partsMode = true;
            syncModeButtons();
            showInfo('ENGINE CUTAWAY');
        }
    }

    controls.addEventListener('click', function (e) {
        var button = e.target.closest('button');
        if (!button) return;
        if (button.dataset.mode) setMode(button.dataset.mode);
        if (button.dataset.action === 'rotate') {
            autoRotate = !autoRotate;
            button.setAttribute('aria-pressed', String(autoRotate));
        }
        if (button.dataset.action === 'explain') setExplain(!explainMode);
        frame();
    });

    function onPointerDown(e) {
        if (!partsMode) return;
        dragging = true;
        lastX = e.clientX;
        lastY = e.clientY;
        try { canvas.setPointerCapture(e.pointerId); } catch (err) { /* no capture */ }
    }

    function onPointerMove(e) {
        if (!dragging || !partsMode) return;
        e.preventDefault();
        orbitYaw += (e.clientX - lastX) * 0.008;
        orbitPitch += (e.clientY - lastY) * 0.006;
        orbitPitch = Math.max(-1.2, Math.min(1.2, orbitPitch));
        lastX = e.clientX;
        lastY = e.clientY;
        frame();
    }

    function onPointerUp() { dragging = false; }
    function onKeyDown(e) {
        if (e.key !== 'Escape') return;
        if (cutawayEngine) {
            toggleCutaway(cutawayEngine);
        } else if (explainMode) {
            setExplain(false);
        } else if (partsMode) {
            setMode('flight');
        } else {
            return;
        }
        frame();
    }

    canvas.addEventListener('pointerdown', onPointerDown);
    canvas.addEventListener('pointermove', onPointerMove, { passive: false });
    canvas.addEventListener('pointerup', onPointerUp);
    canvas.addEventListener('pointercancel', onPointerUp);
    window.addEventListener('keydown', onKeyDown);
    setMode('flight');

    // ---------- section-aware waypoints ----------
    function isDarkSection(section) {
        var bg = getComputedStyle(section).backgroundColor || '';
        var m = bg.match(/[\d.]+/g);
        if (!m || m.length < 3) return true;
        var r = parseFloat(m[0]), g = parseFloat(m[1]), b = parseFloat(m[2]);
        return (0.299 * r + 0.587 * g + 0.114 * b) < 110;
    }

    var waypoints = sections.map(function (_, i) {
        var count = sections.length;
        var t = count > 1 ? i / (count - 1) : 0;
        var baseX = Math.sin(t * Math.PI * 2) * 1.65;
        return {
            baseX: baseX,
            x: baseX,
            y: Math.sin(t * Math.PI * 3) * 0.7,
            z: -0.9 + Math.cos(t * Math.PI * 2) * 1.25,
            rx: Math.sin(t * Math.PI * 2) * 0.3,
            ry: t * Math.PI * 2 + Math.PI * 0.15,
            rz: Math.sin(t * Math.PI * 3) * 0.16,
            scale: 1,
            dark: true,
            opacity: 0.7,
            glow: 0.12,
            light: 12,
            color: new THREE.Color(0xE8CE93)
        };
    });

    function refreshSectionStates() {
        waypoints.forEach(function (wp, i) {
            var dark = isDarkSection(sections[i]);
            wp.dark = dark;
            wp.opacity = dark ? 0.9 : 0.62;
            wp.glow = dark ? 0.2 : 0.14;
            wp.light = dark ? 16 : 9;
            wp.color.set(dark ? 0xE8CE93 : 0x9C7C3C);
        });
        staticRendered = false;
    }

    var responsiveScale = 1;
    function updateResponsiveWaypoints() {
        var isMobile = window.innerWidth < 768;
        responsiveScale = isMobile ? 0.58 : 1;
        waypoints.forEach(function (wp) {
            wp.x = wp.baseX * (isMobile ? 0.58 : 1);
        });
    }

    var offsets = [];
    function measureOffsets() {
        offsets = sections.map(function (s) {
            return s.getBoundingClientRect().top + window.scrollY;
        });
        waypoints.forEach(function (wp, i) {
            var heightFactor = Math.min(1.1, Math.max(0.75, sections[i].offsetHeight / Math.max(1, window.innerHeight) * 0.8));
            wp.scale = heightFactor;
        });
        updateResponsiveWaypoints();
        staticRendered = false;
    }

    function measure() {
        measureOffsets();
        resize();
    }

    function resize() {
        var w = window.innerWidth;
        var h = window.innerHeight;
        renderer.setSize(w, h, false);
        camera.aspect = w / h;
        camera.updateProjectionMatrix();
        updateResponsiveWaypoints();
        staticRendered = false;
        frame();
    }

    function scrollProgress() {
        if (reduceMotion) return 0;
        var y = window.scrollY;
        for (var i = 0; i < offsets.length - 1; i++) {
            if (y < offsets[i + 1]) {
                var span = Math.max(1, offsets[i + 1] - offsets[i]);
                return Math.min(i + 1, Math.max(i, i + (y - offsets[i]) / span));
            }
        }
        return Math.max(0, offsets.length - 1);
    }

    // ---------- pointer parallax ----------
    var pointer = { x: 0, y: 0 };
    var smoothPointer = { x: 0, y: 0 };
    if (!reduceMotion) {
        window.addEventListener('pointermove', function (e) {
            if (partsMode) return;
            pointer.x = (e.clientX / window.innerWidth) * 2 - 1;
            pointer.y = (e.clientY / window.innerHeight) * 2 - 1;
        }, { passive: true });
    }

    function lerp(a, b, t) { return a + (b - a) * t; }
    function smoothstep(t) { return t * t * (3 - 2 * t); }

    // ---------- animation ----------
    var clock = new THREE.Clock();
    var fillColor = new THREE.Color();
    var highlightColor = new THREE.Color();
    var pearlColor = new THREE.Color();
    var WHITE_GOLD = new THREE.Color(0xFFF1CC);
    var PEARL = new THREE.Color(0xF5EFE2);
    var currentProgress = 0;
    var staticRendered = false;
    var lastTime = 0;
    var projected = new THREE.Vector3();

    function updateLabels() {
        scene.updateMatrixWorld(true);
        labels.forEach(function (label) {
            var vis = 0;
            if (label.kind === 'force') vis = explainMix;
            else if (label.kind === 'internal') vis = label.engine === cutawayEngine ? cutawayMix : 0;
            else vis = modeMix;

            label.obj.getWorldPosition(projected);
            projected.project(camera);
            var x = (projected.x * 0.5 + 0.5) * window.innerWidth;
            var y = (-projected.y * 0.5 + 0.5) * window.innerHeight;
            var onScreen = projected.z < 1 && x > -80 && x < window.innerWidth + 80 &&
                y > -40 && y < window.innerHeight + 40;
            label.el.style.transform = 'translate(-50%, -50%) translate(' + x.toFixed(1) + 'px,' + y.toFixed(1) + 'px)';
            label.el.style.opacity = vis.toFixed(2);
            label.el.style.visibility = vis > 0.15 && onScreen ? 'visible' : 'hidden';
        });
    }

    function frame() {
        if (document.hidden) return;
        if (reduceMotion && staticRendered && !dragging) return;

        var time = clock.getElapsedTime();
        var dt = Math.min(0.05, Math.max(0, time - lastTime));
        lastTime = time;

        var targetMix = partsMode ? 1 : 0;
        modeMix = reduceMotion ? targetMix : lerp(modeMix, targetMix, 0.08);
        if (Math.abs(modeMix - targetMix) < 0.001) modeMix = targetMix;

        var targetExplain = explainMode ? 1 : 0;
        explainMix = reduceMotion ? targetExplain : lerp(explainMix, targetExplain, 0.08);
        if (Math.abs(explainMix - targetExplain) < 0.001) explainMix = targetExplain;

        var targetCutaway = cutawayEngine ? 1 : 0;
        cutawayMix = reduceMotion ? targetCutaway : lerp(cutawayMix, targetCutaway, 0.1);
        if (Math.abs(cutawayMix - targetCutaway) < 0.001) cutawayMix = targetCutaway;

        // Both PARTS VIEW and SYSTEMS centre the aircraft for study.
        var viewMix = Math.max(modeMix, explainMix);

        var targetProgress = scrollProgress();
        currentProgress = reduceMotion ? 0 : lerp(currentProgress, targetProgress, 0.16);
        if (Math.abs(currentProgress - targetProgress) < 0.001) currentProgress = targetProgress;

        var p = currentProgress;
        var i0 = Math.floor(p);
        var i1 = Math.min(waypoints.length - 1, i0 + 1);
        var t = smoothstep(p - i0);
        var a = waypoints[i0];
        var b = waypoints[i1];

        var flightX = lerp(a.x, b.x, t);
        var flightY = lerp(a.y, b.y, t);
        var flightZ = lerp(a.z, b.z, t);
        var flightRX = lerp(a.rx, b.rx, t);
        var flightRY = lerp(a.ry, b.ry, t);
        var flightRZ = lerp(a.rz, b.rz, t);
        var flightScale = lerp(a.scale, b.scale, t) * responsiveScale;
        var flightOpacity = lerp(a.opacity, b.opacity, t);
        var flightGlow = lerp(a.glow, b.glow, t);

        if ((partsMode || explainMode) && autoRotate && !dragging && !reduceMotion) orbitYaw += dt * 0.25;

        group.position.set(
            lerp(flightX, 0, viewMix),
            lerp(flightY, 0, viewMix),
            lerp(flightZ, 0.5, viewMix)
        );
        group.rotation.set(
            lerp(flightRX, orbitPitch, viewMix),
            lerp(flightRY, orbitYaw, viewMix),
            lerp(flightRZ, 0, viewMix)
        );
        var partsScale = window.innerWidth < 768 ? 0.55 : 0.88;
        var scale = lerp(flightScale, partsScale, viewMix);
        group.scale.setScalar(scale);

        parts.forEach(function (part) {
            var offset = part.userData.explode;
            part.position.set(offset.x * modeMix, offset.y * modeMix, offset.z * modeMix);
        });

        fillColor.copy(a.color).lerp(b.color, t);
        highlightColor.copy(fillColor).lerp(WHITE_GOLD, 0.4);
        pearlColor.copy(PEARL).lerp(fillColor, 0.18);
        goldMaterial.color.copy(fillColor);
        paleMaterial.color.copy(highlightColor);
        fuselageMaterial.color.copy(pearlColor);
        glowMaterial.uniforms.uColor.value.copy(fillColor);
        glowMaterial.uniforms.uOpacity.value = lerp(flightGlow, 0.2, viewMix);
        followLight.color.copy(fillColor);
        followLight.intensity = lerp(a.light, b.light, t);
        followLight.position.set(group.position.x + 1.2, group.position.y + 1.5, group.position.z + 3);
        canvas.style.opacity = lerp(flightOpacity, 0.92, viewMix).toFixed(3);

        if (!reduceMotion) {
            var bank = Math.sin(time * 0.55) * 0.1;
            var pitch = Math.sin(time * 0.4) * 0.03;
            airplane.rotation.z = lerp(bank, 0, viewMix);
            airplane.rotation.x = lerp(pitch, 0, viewMix);
            paleMaterial.emissiveIntensity = 0.2 + Math.sin(time * 1.6) * 0.06;

            // Spin the visible fans at different speeds for a sense of power.
            fans.forEach(function (fan, idx) {
                fan.rotation.y = time * (idx === 0 ? -2.4 : 2.4);
            });

            dust.rotation.y = time * 0.02;
            dust.rotation.x = Math.sin(time * 0.1) * 0.05;
            for (var j = 0; j < DUST_COUNT; j++) {
                dustPositions[j * 3 + 1] = dustBasePositions[j * 3 + 1] + Math.sin(time * 0.18 + j * 0.7) * 0.06;
            }
            dustGeometry.attributes.position.needsUpdate = true;

            smoothPointer.x = lerp(smoothPointer.x, pointer.x, 0.045);
            smoothPointer.y = lerp(smoothPointer.y, pointer.y, 0.045);
            camera.position.x = lerp(smoothPointer.x * 0.38, 0, viewMix);
            camera.position.y = lerp(-smoothPointer.y * 0.26, 0, viewMix);
            camera.lookAt(0, 0, 0);
        }

        // Fade the outer engine shell and reveal internals on cutaway.
        engineShells.forEach(function (entry) {
            var active = entry.side === cutawayEngine;
            var op = active ? lerp(1, 0.08, cutawayMix) : 1;
            entry.material.color.copy(highlightColor);
            entry.material.opacity = op;
            entry.edgeMaterial.opacity = op;
            entry.group.visible = op > 0.05;
        });
        engineInternals.forEach(function (entry) {
            entry.group.visible = entry.side === cutawayEngine && cutawayMix > 0.02;
        });

        // Animate the four force arrows and the airflow streamlines in SYSTEMS mode.
        arrows.forEach(function (arrow) {
            arrow.line.material.opacity = explainMix * 0.9;
            arrow.cone.material.opacity = explainMix * 0.95;
        });
        airflowLineMaterial.opacity = explainMix * 0.45;
        airflowDotMaterial.opacity = explainMix * 0.95;
        if (!reduceMotion && explainMix > 0.01) {
            airflowDots.forEach(function (item) {
                item.mesh.position.copy(item.curve.getPointAt((time * 0.12 + item.offset) % 1));
            });
        }

        updateLabels();

        // Debug hook for local verification of scroll-linked motion and exploded parts.
        window.__threePlaneDebug = {
            type: 'boeing-787-3d-parts',
            mode: explainMode ? 'systems' : (partsMode ? 'parts' : 'flight'),
            explode: Math.round(modeMix * 1000) / 1000,
            explain: Math.round(explainMix * 1000) / 1000,
            cutaway: cutawayEngine,
            cutawayMix: Math.round(cutawayMix * 1000) / 1000,
            parts: parts.length,
            internalLabels: labels.filter(function (l) { return l.kind === 'internal'; }).length,
            forceLabels: labels.filter(function (l) { return l.kind === 'force'; }).length,
            progress: Math.round(p * 1000) / 1000,
            target: Math.round(targetProgress * 1000) / 1000,
            x: Math.round(group.position.x * 1000) / 1000,
            y: Math.round(group.position.y * 1000) / 1000,
            z: Math.round(group.position.z * 1000) / 1000,
            rotY: Math.round(group.rotation.y * 1000) / 1000,
            scale: Math.round(scale * 1000) / 1000,
            opacity: canvas.style.opacity,
            glow: Math.round(glowMaterial.uniforms.uOpacity.value * 1000) / 1000,
            dark: a.dark
        };

        renderer.render(scene, camera);
        if (reduceMotion && !dragging) staticRendered = true;
    }

    function onVisibilityChange() {
        if (document.hidden) return;
        lastTime = clock.getElapsedTime();
        staticRendered = false;
        frame();
    }

    function dispose() {
        renderer.setAnimationLoop(null);
        if (layoutObserver) layoutObserver.disconnect();
        if (themeObserver) themeObserver.disconnect();
        window.removeEventListener('visibilitychange', onVisibilityChange);
        canvas.removeEventListener('pointerdown', onPointerDown);
        canvas.removeEventListener('pointermove', onPointerMove);
        canvas.removeEventListener('pointerup', onPointerUp);
        canvas.removeEventListener('pointercancel', onPointerUp);
        window.removeEventListener('keydown', onKeyDown);
        disposables.forEach(function (resource) { resource.dispose(); });
        envRT.dispose();
        pmrem.dispose();
        renderer.dispose();
        canvas.remove();
        controls.remove();
        labelsLayer.remove();
        infoPanel.remove();
        uiStyle.remove();
    }

    var layoutObserver = null;
    if (window.ResizeObserver) {
        layoutObserver = new ResizeObserver(measureOffsets);
        layoutObserver.observe(document.querySelector('main') || document.body);
    }

    var themeObserver = null;
    if (window.MutationObserver) {
        themeObserver = new MutationObserver(refreshSectionStates);
        themeObserver.observe(document.documentElement, {
            attributes: true,
            attributeFilter: ['class']
        });
    }

    refreshSectionStates();
    window.addEventListener('resize', resize, { passive: true });
    window.addEventListener('load', measure);
    window.addEventListener('visibilitychange', onVisibilityChange);
    window.addEventListener('pagehide', dispose, { once: true });
    measure();
    // Local-only debug hook: manually render when the browser pauses rAF in background tabs.
    window.__threePlaneRender = frame;
    frame();
    renderer.setAnimationLoop(frame);
})();
