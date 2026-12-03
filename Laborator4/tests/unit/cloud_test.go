package unit

// Tests of what Lab 4 adds for AWS: the Amazon Keyspaces connection, TLS
// towards ElastiCache and the build version the deployment checks.

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gocql/gocql"

	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/datawarehouse/store"
	"pad-lab4/src/proxy/cache"
)

func TestKeyspacesClusterConfig(t *testing.T) {
	c := store.ClusterConfig(store.CassandraConfig{
		Hosts: []string{"localhost"}, Keyspace: "pad_lab4", Consistency: "QUORUM",
		Keyspaces: true, Region: "eu-central-1",
	})
	if want := "cassandra.eu-central-1.amazonaws.com"; len(c.Hosts) != 1 || c.Hosts[0] != want {
		t.Fatalf("hosts = %v, want the regional endpoint %s", c.Hosts, want)
	}
	if c.Port != 9142 {
		t.Errorf("port = %d, want 9142 (Keyspaces accepts TLS only, on 9142)", c.Port)
	}
	if c.SslOpts == nil || c.SslOpts.Config == nil || c.SslOpts.Config.ServerName != c.Hosts[0] || c.SslOpts.Config.InsecureSkipVerify {
		t.Errorf("TLS must verify the certificate of %s, got %+v", c.Hosts[0], c.SslOpts)
	}
	if c.Consistency != gocql.LocalQuorum {
		t.Errorf("consistency = %v, want LOCAL_QUORUM (the only write consistency of Keyspaces)", c.Consistency)
	}
	if c.Authenticator == nil {
		t.Error("no SigV4 authenticator")
	}
}

func TestCassandraClusterConfigUnchanged(t *testing.T) {
	c := store.ClusterConfig(store.CassandraConfig{Hosts: []string{"cassandra-1", "cassandra-2"}, Consistency: "QUORUM"})
	if len(c.Hosts) != 2 || c.Port != 9042 || c.SslOpts != nil || c.Authenticator != nil {
		t.Fatalf("the docker compose cluster must keep plain CQL on 9042: hosts %v port %d tls %v", c.Hosts, c.Port, c.SslOpts)
	}
	if c.Consistency != gocql.Quorum {
		t.Errorf("consistency = %v, want QUORUM", c.Consistency)
	}
}

func TestKeyspacesExplicitEndpoint(t *testing.T) {
	c := store.ClusterConfig(store.CassandraConfig{
		Hosts: []string{"cassandra-fips.us-east-1.amazonaws.com"}, Keyspaces: true, Region: "us-east-1",
	})
	if c.Hosts[0] != "cassandra-fips.us-east-1.amazonaws.com" || c.SslOpts.Config.ServerName != c.Hosts[0] {
		t.Fatalf("an explicit endpoint must be used and verified: %v %q", c.Hosts, c.SslOpts.Config.ServerName)
	}
}

func TestRedisTLSOption(t *testing.T) {
	plain := cache.NewRedis("localhost:6379", 0)
	defer plain.Close()
	if plain.Client().Options().TLSConfig != nil {
		t.Fatal("TLS must stay off by default (docker compose Redis)")
	}
	r := cache.NewRedis("master.pad-lab4.abc123.euc1.cache.amazonaws.com:6379", 0, cache.WithTLS())
	defer r.Close()
	tc := r.Client().Options().TLSConfig
	if tc == nil || tc.ServerName != "master.pad-lab4.abc123.euc1.cache.amazonaws.com" || tc.InsecureSkipVerify {
		t.Fatalf("TLS must verify the ElastiCache host name, got %+v", tc)
	}
}

func TestVersionHandler(t *testing.T) {
	old := logx.Version
	logx.Version = "0123abc"
	defer func() { logx.Version = old }()

	rec := httptest.NewRecorder()
	httpx.VersionHandler("dw", "dw-1").ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/version", nil))
	var got map[string]string
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got["version"] != "0123abc" || got["node"] != "dw-1" || got["component"] != "dw" {
		t.Fatalf("GET /version = %v", got)
	}
	if rec.Header().Get("Cache-Control") != "no-store" {
		t.Error("the version must not be cached")
	}
}
