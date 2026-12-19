package main

import (
	"strings"
	"testing"
)

const sheet = `topic,rank,channel,handle,subs,channel_id
Business,1,Biz One,@bizone,1M,UCbiz000000000000000001
Business,10,Biz Ten,,1M,UCbiz000000000000000010
Business,11,Biz Eleven,@biz11,1M,UCbiz000000000000000011
TV,1,Late Show,@lateshow,9M,UCtv0000000000000000001
TV Shows,2,Talk Show,@talk,9M,UCtv0000000000000000002
TV,15,Deep TV,@deep,9M,UCtv0000000000000000015
Entertain (MrBeast-style),3,Fun Three, @fun3 ,5M, UCfun000000000000000003
Travel,x,Bad Rank,@bad,1M,UCtrv000000000000000001
`

func TestReadChannelSheetDefaultTopSkipsTV(t *testing.T) {
	chans, skipped, err := readChannelSheet(strings.NewReader(sheet), defaultChannelsPerTopic)
	if err != nil {
		t.Fatal(err)
	}
	if defaultChannelsPerTopic != 10 {
		t.Fatalf("default channels per topic = %d, want 10", defaultChannelsPerTopic)
	}
	var ids []string
	for _, c := range chans {
		ids = append(ids, c.ID)
		if c.DefaultTopicID == nil || *c.DefaultTopicID == 7 {
			t.Fatalf("%s has topic %v", c.ID, c.DefaultTopicID)
		}
	}
	if got := strings.Join(ids, ","); got != "UCbiz000000000000000001,UCbiz000000000000000010,UCfun000000000000000003" {
		t.Fatalf("imported %s", got)
	}
	if skipped != 2 { // TV rank 1 and 2; rank 15 is past -top anyway
		t.Fatalf("skipped = %d, want 2", skipped)
	}
	if *chans[0].DefaultTopicID != 1 || *chans[2].DefaultTopicID != 10 {
		t.Fatalf("topics %d %d", *chans[0].DefaultTopicID, *chans[2].DefaultTopicID)
	}
	if chans[0].Handle == nil || *chans[0].Handle != "@bizone" || chans[1].Handle != nil || *chans[2].Handle != "@fun3" {
		t.Fatalf("handles %v %v %v", chans[0].Handle, chans[1].Handle, chans[2].Handle)
	}
}

func TestReadChannelSheetTop(t *testing.T) {
	chans, skipped, err := readChannelSheet(strings.NewReader(sheet), 20)
	if err != nil || len(chans) != 4 || skipped != 3 {
		t.Fatalf("top 20: %d channels, %d skipped, %v", len(chans), skipped, err)
	}
	chans, skipped, err = readChannelSheet(strings.NewReader(sheet), 1)
	if err != nil || len(chans) != 1 || skipped != 1 {
		t.Fatalf("top 1: %d channels, %d skipped, %v", len(chans), skipped, err)
	}
	if _, _, err := readChannelSheet(strings.NewReader(sheet), 0); err == nil {
		t.Fatal("-top 0 accepted")
	}
}

func TestReadChannelSheetErrors(t *testing.T) {
	cases := map[string]string{
		"empty":          ``,
		"missing column": "topic,rank,channel,handle\nBusiness,1,A,@a\n",
		"unknown topic":  "topic,rank,channel,handle,channel_id\nPodcasts,1,A,@a,UCa\n",
		"no channel id":  "topic,rank,channel,handle,channel_id\nBusiness,1,A,@a,@a\n",
		"bad csv":        "topic,rank,channel,handle,channel_id\nBusiness,1,\"A,@a,UCa\n",
	}
	for name, in := range cases {
		if _, _, err := readChannelSheet(strings.NewReader(in), 10); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
	// A TV row without a channel id is skipped before it is checked.
	if chans, skipped, err := readChannelSheet(strings.NewReader("topic,rank,channel,handle,channel_id\ntv,1,A,@a,\n"), 10); err != nil || len(chans) != 0 || skipped != 1 {
		t.Fatalf("tv row: %v %d %v", chans, skipped, err)
	}
}

func TestTopicID(t *testing.T) {
	cases := []struct {
		name     string
		id       int16
		skip, ok bool
	}{
		{"Business", 1, false, true}, {" tech & AI", 2, false, true}, {"Science", 3, false, true},
		{"Daily life", 4, false, true}, {"Travel", 5, false, true}, {"Food", 6, false, true},
		{"Movie reviews", 8, false, true}, {"History", 9, false, true}, {"Entertainment", 10, false, true},
		{"TV", 0, true, true}, {"tv shows", 0, true, true}, {"Podcasts", 0, false, false}, {"", 0, false, false},
	}
	for _, c := range cases {
		id, skip, ok := topicID(c.name)
		if id != c.id || skip != c.skip || ok != c.ok {
			t.Errorf("topicID(%q) = %d %v %v, want %d %v %v", c.name, id, skip, ok, c.id, c.skip, c.ok)
		}
	}
	for _, tp := range topicIDs {
		if tp.id == 7 {
			t.Fatal("retired topic 7 still mapped")
		}
	}
}

func TestTopicFlag(t *testing.T) {
	if p, err := topicFlag(0); err != nil || p != nil {
		t.Fatalf("0: %v %v", p, err)
	}
	if p, err := topicFlag(10); err != nil || p == nil || *p != 10 {
		t.Fatalf("10: %v %v", p, err)
	}
	for _, n := range []int{7, -1, 11, 1 << 20} {
		if _, err := topicFlag(n); err == nil {
			t.Errorf("%d accepted", n)
		}
	}
}
