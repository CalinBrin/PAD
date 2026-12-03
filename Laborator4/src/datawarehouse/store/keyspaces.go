package store

import (
	"crypto/tls"
	"fmt"

	"github.com/aws/aws-sdk-go/aws/session"
	sigv4 "github.com/aws/aws-sigv4-auth-cassandra-gocql-driver-plugin/sigv4"
	"github.com/gocql/gocql"
)

// Amazon Keyspaces is the managed, Cassandra-compatible database of AWS. It is
// ready here for an account that allows it: on the AWS Free plan Keyspaces is
// not available and the system uses Cassandra on an EC2 instance (ADR 0102).
// The same driver and the same queries are used, with these differences:
//
//   - connection: the regional endpoint cassandra.<region>.amazonaws.com on
//     port 9142, TLS only, and SigV4 authentication with the credentials of
//     the EC2 instance role (no password anywhere);
//   - consistency: writes are always LOCAL_QUORUM (3 copies in 3 availability
//     zones, 2 must confirm); reads use LOCAL_QUORUM too, so a read sees every
//     acknowledged write, as QUORUM did on the 3-node cluster;
//   - no secondary indexes and no COUNT(*): the change feed and the total of
//     a list page are computed by a scan of the table (fine at the sizes of
//     this laboratory, a few hundred rows; see the ADR for the limit);
//   - no SERIAL reads: the outcome of a lightweight transaction whose answer
//     was lost is resolved with a LOCAL_QUORUM read (resolveCAS);
//   - the schema is created with the keyspace (aws_keyspaces_table in
//     Terraform), not by `datawarehouse -migrate`.

// KeyspacesEndpoint is the regional endpoint of Amazon Keyspaces.
func KeyspacesEndpoint(region string) string {
	return fmt.Sprintf("cassandra.%s.amazonaws.com", region)
}

// keyspacesCluster adapts the cluster configuration to Amazon Keyspaces.
func keyspacesCluster(c *gocql.ClusterConfig, cfg CassandraConfig) {
	host := KeyspacesEndpoint(cfg.Region)
	if len(cfg.Hosts) > 0 && cfg.Hosts[0] != "" && cfg.Hosts[0] != "localhost" {
		host = cfg.Hosts[0]
	}
	c.Hosts = []string{host}
	c.Port = 9142
	// The certificate names the regional endpoint; the peers the driver
	// discovers are IP addresses, so the name to verify is set explicitly
	// (otherwise gocql would verify each IP and fail).
	c.SslOpts = &gocql.SslOptions{
		Config:                 &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12},
		EnableHostVerification: true,
	}
	c.Consistency = gocql.LocalQuorum
	c.Authenticator = sigv4.NewAwsAuthenticatorWithCredentialCallback(cfg.Region, instanceCredentials())
}

// instanceCredentials returns the credentials of the default AWS chain (on
// EC2: the instance role, through the instance metadata service). They are
// asked again for every new connection: the role's credentials expire after a
// few hours and the SDK refreshes them, whereas sigv4.NewAwsAuthenticator
// would keep the first ones forever.
func instanceCredentials() sigv4.SigV4CredentialsCallback {
	sess := session.Must(session.NewSession())
	return func() (sigv4.SigV4Credentials, error) {
		v, err := sess.Config.Credentials.Get()
		if err != nil {
			return sigv4.SigV4Credentials{}, err
		}
		return sigv4.SigV4Credentials{AccessKeyId: v.AccessKeyID, SecretAccessKey: v.SecretAccessKey, SessionToken: v.SessionToken}, nil
	}
}
