<?php
/**
 * DigitalOcean Metadata Service Simulator
 * Mimics http://169.254.169.254/metadata/v1/
 */

header('Content-Type: text/plain');

// Read the test SSH public key from file
$ssh_key_file = dirname(__DIR__, 2) . '/key.pub';
$ssh_public_key = file_exists($ssh_key_file) ? trim(file_get_contents($ssh_key_file)) : 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB... (key file not found)';

$metadata = [
    'hostname' => 'ajo-test',
    'id' => '123456789',
    'region' => 'nyc3',
    'public_keys' => [
        $ssh_public_key
    ]
];

$path = $_SERVER['REQUEST_URI'];

error_log("[DigitalOcean] Request: $path from {$_SERVER['REMOTE_ADDR']}");

if ($path === '/metadata/v1/hostname') {
    echo $metadata['hostname'];
} elseif ($path === '/metadata/v1/public-keys') {
    echo implode("\n", $metadata['public_keys']);
} elseif ($path === '/metadata/v1/user-data') {
    header('Content-Type: text/x-shellscript');
    echo <<<'USERDATA'
#!/bin/sh
# User data script - executes on first boot
echo 'User data executed successfully' > /tmp/userdata.log
date >> /tmp/userdata.log
USERDATA;
} elseif ($path === '/metadata/v1/id') {
    echo $metadata['id'];
} elseif ($path === '/metadata/v1/region') {
    echo $metadata['region'];
} elseif (preg_match('#^/metadata/v1/#', $path)) {
    header('Content-Type: application/json');
    echo json_encode($metadata, JSON_PRETTY_PRINT);
} else {
    http_response_code(404);
    echo "Not found";
}
