<?php
/**
 * AWS EC2 Instance Metadata Service (IMDS) Simulator
 * Mimics http://169.254.169.254/latest/
 * Supports both IMDSv1 and IMDSv2
 */

// Read the test SSH public key from file
$ssh_key_file = dirname(__DIR__, 2) . '/key.pub';
$ssh_public_key = file_exists($ssh_key_file) ? trim(file_get_contents($ssh_key_file)) : 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB... (key file not found)';

$metadata = [
    'hostname' => 'ip-10-0-1-100.ec2.internal',
    'instance-id' => 'i-1234567890abcdef0',
    'instance-type' => 't3.micro',
    'ami-id' => 'ami-ajo',
    'region' => 'us-east-1',
    'availability-zone' => 'us-east-1a',
    'local-ipv4' => '10.0.1.100',
    'public-ipv4' => '54.123.45.67',
    'public-keys' => [
        '0=my-key-pair',
        $ssh_public_key
    ]
];

$path = $_SERVER['REQUEST_URI'];
$method = $_SERVER['REQUEST_METHOD'];

error_log("[AWS] $method $path from {$_SERVER['REMOTE_ADDR']}");

// IMDSv2: Token generation
if ($path === '/latest/api/token' && $method === 'PUT') {
    header('Content-Type: text/plain');
    $ttl = $_SERVER['HTTP_X_AWS_EC2_METADATA_TOKEN_TTL_SECONDS'] ?? 21600;
    // Simple token (in real AWS, this would be cryptographically secure)
    $token = base64_encode("imdsv2-token-" . time());
    echo $token;
    exit;
}

// For IMDSv2, check token (but we'll be lenient for testing)
$hasToken = isset($_SERVER['HTTP_X_AWS_EC2_METADATA_TOKEN']);

header('Content-Type: text/plain');

// Meta-data endpoints
if ($path === '/latest/meta-data/hostname') {
    echo $metadata['hostname'];
} elseif ($path === '/latest/meta-data/instance-id') {
    echo $metadata['instance-id'];
} elseif ($path === '/latest/meta-data/instance-type') {
    echo $metadata['instance-type'];
} elseif ($path === '/latest/meta-data/ami-id') {
    echo $metadata['ami-id'];
} elseif ($path === '/latest/meta-data/placement/region') {
    echo $metadata['region'];
} elseif ($path === '/latest/meta-data/placement/availability-zone') {
    echo $metadata['availability-zone'];
} elseif ($path === '/latest/meta-data/local-ipv4') {
    echo $metadata['local-ipv4'];
} elseif ($path === '/latest/meta-data/public-ipv4') {
    echo $metadata['public-ipv4'];
} elseif ($path === '/latest/meta-data/public-keys/') {
    echo "0=my-key-pair";
} elseif ($path === '/latest/meta-data/public-keys/0/openssh-key') {
    echo $metadata['public-keys'][1];
} elseif ($path === '/latest/meta-data/' || $path === '/latest/meta-data') {
    echo "ami-id\n";
    echo "hostname\n";
    echo "instance-id\n";
    echo "instance-type\n";
    echo "local-ipv4\n";
    echo "placement/\n";
    echo "public-ipv4\n";
    echo "public-keys/\n";
} elseif ($path === '/latest/user-data') {
    header('Content-Type: text/x-shellscript');
    echo "#!/bin/sh\n";
    echo "echo 'AWS user-data executed' > /tmp/userdata.log\n";
    echo "date >> /tmp/userdata.log\n";
} elseif (preg_match('#^/latest/#', $path)) {
    header('Content-Type: application/json');
    echo json_encode($metadata, JSON_PRETTY_PRINT);
} else {
    http_response_code(404);
    echo "Not found";
}
