<?php
/**
 * Azure Instance Metadata Service (IMDS) Simulator
 * Mimics http://169.254.169.254/metadata/instance
 * Requires "Metadata: true" header
 */

// Read the test SSH public key from file
$ssh_key_file = dirname(__DIR__, 2) . '/key.pub';
$ssh_public_key = file_exists($ssh_key_file) ? trim(file_get_contents($ssh_key_file)) : 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB... (key file not found)';

$metadata = [
    'compute' => [
        'azEnvironment' => 'AzurePublicCloud',
        'location' => 'eastus',
        'name' => 'ajo-test',
        'osType' => 'Linux',
        'vmId' => '12345678-1234-1234-1234-123456789abc',
        'vmSize' => 'Standard_B1s',
        'subscriptionId' => '12345678-1234-1234-1234-123456789abc',
        'resourceGroupName' => 'ajo-test-rg',
        'publicKeys' => [
            [
                'keyData' => $ssh_public_key,
                'path' => '/home/ajo/.ssh/authorized_keys'
            ]
        ]
    ],
    'network' => [
        'interface' => [
            [
                'ipv4' => [
                    'ipAddress' => [
                        [
                            'privateIpAddress' => '10.0.1.4',
                            'publicIpAddress' => '52.123.45.67'
                        ]
                    ]
                ],
                'macAddress' => '000D3AF806EC'
            ]
        ]
    ]
];

$path = $_SERVER['REQUEST_URI'];
$hasMetadataHeader = isset($_SERVER['HTTP_METADATA']) && $_SERVER['HTTP_METADATA'] === 'true';

error_log("[Azure] Request: $path from {$_SERVER['REMOTE_ADDR']}, Metadata header: " . ($hasMetadataHeader ? 'yes' : 'no'));

// Azure IMDS requires the Metadata: true header
if (!$hasMetadataHeader && strpos($path, '/metadata/') !== false) {
    http_response_code(400);
    header('Content-Type: application/json');
    echo json_encode(['error' => 'Required metadata header not specified']);
    exit;
}

header('Content-Type: application/json');

if (preg_match('#^/metadata/instance#', $path)) {
    // Parse query string for api-version
    $query = [];
    if (strpos($path, '?') !== false) {
        parse_str(parse_url($path, PHP_URL_QUERY), $query);
    }

    if (!isset($query['api-version'])) {
        http_response_code(400);
        echo json_encode(['error' => 'api-version parameter required']);
        exit;
    }

    echo json_encode($metadata, JSON_PRETTY_PRINT);
} elseif ($path === '/metadata/identity/oauth2/token') {
    // Managed Identity endpoint (optional)
    echo json_encode([
        'access_token' => 'mock-access-token',
        'expires_in' => 3600,
        'token_type' => 'Bearer'
    ], JSON_PRETTY_PRINT);
} elseif (preg_match('#^/metadata/attested/document#', $path)) {
    // Attested data (signed document)
    echo json_encode([
        'signature' => base64_encode('mock-signature'),
        'encoding' => 'pkcs7'
    ], JSON_PRETTY_PRINT);
} else {
    http_response_code(404);
    header('Content-Type: text/plain');
    echo "Not found";
}
