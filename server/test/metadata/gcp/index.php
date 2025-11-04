<?php
/**
 * GCP Compute Engine Metadata Service Simulator
 * Mimics http://169.254.169.254/computeMetadata/v1/
 * Requires "Metadata-Flavor: Google" header
 */

// Read the test SSH public key from file
$ssh_key_file = dirname(__DIR__, 2) . '/key.pub';
$ssh_public_key = file_exists($ssh_key_file) ? trim(file_get_contents($ssh_key_file)) : 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB... (key file not found)';

$metadata = [
    'instance' => [
        'id' => '1234567890123456789',
        'name' => 'ajo-test',
        'hostname' => 'ajo-test.c.project-id.internal',
        'zone' => 'projects/123456789/zones/us-central1-a',
        'machineType' => 'projects/123456789/machineTypes/e2-micro',
        'networkInterfaces' => [
            [
                'network' => 'projects/123456789/networks/default',
                'subnetwork' => 'projects/123456789/regions/us-central1/subnetworks/default',
                'ip' => '10.128.0.2',
                'accessConfigs' => [
                    [
                        'externalIp' => '35.123.45.67',
                        'type' => 'ONE_TO_ONE_NAT'
                    ]
                ]
            ]
        ],
        'serviceAccounts' => [
            'default' => [
                'email' => 'default@developer.gserviceaccount.com',
                'scopes' => [
                    'https://www.googleapis.com/auth/devstorage.read_only',
                    'https://www.googleapis.com/auth/logging.write'
                ]
            ]
        ]
    ],
    'project' => [
        'projectId' => 'my-gcp-project',
        'numericProjectId' => '123456789',
        'attributes' => [
            'ssh-keys' => "ajo:$ssh_public_key\n"
        ]
    ]
];

$path = $_SERVER['REQUEST_URI'];
$hasFlavorHeader = isset($_SERVER['HTTP_METADATA_FLAVOR']) && $_SERVER['HTTP_METADATA_FLAVOR'] === 'Google';

error_log("[GCP] Request: $path from {$_SERVER['REMOTE_ADDR']}, Metadata-Flavor: " . ($hasFlavorHeader ? 'Google' : 'missing'));

// GCP requires the Metadata-Flavor: Google header
if (!$hasFlavorHeader && strpos($path, '/computeMetadata/') !== false) {
    http_response_code(403);
    header('Content-Type: text/plain');
    echo "Missing Metadata-Flavor: Google header";
    exit;
}

header('Metadata-Flavor: Google');

$format = $_GET['alt'] ?? 'text';
$recursive = isset($_GET['recursive']) && $_GET['recursive'] === 'true';

if ($path === '/computeMetadata/v1/instance/hostname') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['hostname'];
} elseif ($path === '/computeMetadata/v1/instance/name') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['name'];
} elseif ($path === '/computeMetadata/v1/instance/id') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['id'];
} elseif ($path === '/computeMetadata/v1/instance/zone') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['zone'];
} elseif ($path === '/computeMetadata/v1/instance/network-interfaces/0/ip') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['networkInterfaces'][0]['ip'];
} elseif ($path === '/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip') {
    header('Content-Type: text/plain');
    echo $metadata['instance']['networkInterfaces'][0]['accessConfigs'][0]['externalIp'];
} elseif (preg_match('#^/computeMetadata/v1/instance/attributes/ssh-keys#', $path)) {
    header('Content-Type: text/plain');
    echo $metadata['project']['attributes']['ssh-keys'];
} elseif (preg_match('#^/computeMetadata/v1/project/attributes/ssh-keys#', $path)) {
    header('Content-Type: text/plain');
    echo $metadata['project']['attributes']['ssh-keys'];
} elseif ($path === '/computeMetadata/v1/project/project-id') {
    header('Content-Type: text/plain');
    echo $metadata['project']['projectId'];
} elseif ($path === '/computeMetadata/v1/instance/attributes/startup-script' || $path === '/computeMetadata/v1/instance/attributes/user-data') {
    header('Content-Type: text/x-shellscript');
    echo "#!/bin/sh\n";
    echo "echo 'GCP startup script executed' > /tmp/userdata.log\n";
    echo "date >> /tmp/userdata.log\n";
} elseif (preg_match('#^/computeMetadata/v1/instance/?$#', $path) && $recursive) {
    header('Content-Type: application/json');
    echo json_encode($metadata['instance'], JSON_PRETTY_PRINT);
} elseif (preg_match('#^/computeMetadata/v1/#', $path)) {
    if ($format === 'json') {
        header('Content-Type: application/json');
        echo json_encode($metadata, JSON_PRETTY_PRINT);
    } else {
        header('Content-Type: text/plain');
        echo "hostname\nid\nname\nzone\nnetwork-interfaces/\nattributes/";
    }
} else {
    http_response_code(404);
    header('Content-Type: text/plain');
    echo "Not found";
}
