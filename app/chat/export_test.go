package chat

import (
	"context"
	"math"
	"testing"

	"github.com/gotd/td/telegram/query/messages"
	"github.com/gotd/td/tg"
	"github.com/stretchr/testify/require"
)

func TestExportHistoryContinuesAfterShortPage(t *testing.T) {
	ctx := t.Context()
	opts := ExportOptions{Type: ExportTypeTime, Input: []int{100, 200}}
	requests := []messages.Request{
		{OffsetDate: 201, Limit: 100},
		{OffsetID: 9, Limit: 100},
		{OffsetID: 7, Limit: 100},
		{OffsetID: 5, Limit: 100},
	}
	pages := []tg.MessagesMessagesClass{
		&tg.MessagesMessagesSlice{Messages: []tg.MessageClass{
			&tg.Message{ID: 9, Date: 200},
			&tg.Message{ID: 10, Date: 200},
		}},
		&tg.MessagesMessagesSlice{Messages: []tg.MessageClass{
			&tg.MessageEmpty{ID: 7},
			&tg.Message{ID: 8, Date: 200}, // Same timestamp as the first page's cursor.
		}},
		&tg.MessagesMessagesSlice{Messages: []tg.MessageClass{
			&tg.Message{ID: 5, Date: 199},
		}},
		&tg.MessagesMessagesSlice{},
	}

	var calls int
	q := messages.QueryFunc(func(_ context.Context, req messages.Request) (tg.MessagesMessagesClass, error) {
		require.Less(t, calls, len(requests))
		require.Equal(t, requests[calls], req)
		page := pages[calls]
		calls++
		return page, nil
	})

	var ids []int
	for msg, err := range exportHistory(ctx, q, opts) {
		require.NoError(t, err)
		ids = append(ids, msg.GetID())
	}
	require.Equal(t, []int{10, 9, 8, 5}, ids)
	require.Equal(t, len(requests), calls)
}

func TestExportHistoryInitialOffset(t *testing.T) {
	for _, tt := range []struct {
		name string
		typ  ExportType
		end  int
		want messages.Request
	}{
		{"unbounded time", ExportTypeTime, math.MaxInt, messages.Request{Limit: 100}},
		{"unbounded ID", ExportTypeId, math.MaxInt, messages.Request{Limit: 100}},
		{"inclusive ID", ExportTypeId, 42, messages.Request{OffsetID: 43, Limit: 100}},
		{"maximum wire ID", ExportTypeId, math.MaxInt32, messages.Request{Limit: 100}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var calls int
			q := messages.QueryFunc(func(_ context.Context, req messages.Request) (tg.MessagesMessagesClass, error) {
				calls++
				require.Equal(t, tt.want, req)
				return &tg.MessagesMessages{}, nil
			})

			opts := ExportOptions{Type: tt.typ, Input: []int{0, tt.end}}
			for _, err := range exportHistory(t.Context(), q, opts) {
				t.Fatalf("empty response yielded a result: %v", err)
			}
			require.Equal(t, 1, calls)
		})
	}
}

func TestBoundedPreviewUsesOnlyOneHistoryPage(t *testing.T) {
	for _, tc := range []struct {
		name  string
		limit int
		page  tg.MessageClassArray
		ids   []int
	}{
		{"short", 30, tg.MessageClassArray{&tg.Message{ID: 18}}, []int{18}},
		{"empty", 1, nil, nil},
		{"full", 2, tg.MessageClassArray{&tg.Message{ID: 1}, &tg.Message{ID: 2}}, []int{2, 1}},
		{"excess", 2, tg.MessageClassArray{
			&tg.Message{ID: 7}, &tg.MessageEmpty{ID: 9}, &tg.Message{ID: 8},
		}, []int{8}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			q := messages.QueryFunc(func(_ context.Context, req messages.Request) (tg.MessagesMessagesClass, error) {
				calls++
				require.Equal(t, 1, calls)
				require.Equal(t, messages.Request{OffsetDate: 201, Limit: tc.limit}, req)
				return &tg.MessagesMessagesSlice{Messages: tc.page}, nil
			})
			opts := ExportOptions{Type: ExportTypeTime, Input: []int{100, 200}, ScanLimit: tc.limit}
			var ids []int
			for m, err := range exportHistory(t.Context(), q, opts) {
				require.NoError(t, err)
				ids = append(ids, m.GetID())
			}
			require.Equal(t, 1, calls)
			require.Equal(t, tc.ids, ids)
		})
	}
}

func TestInvalidPreviewLimitNeverQueries(t *testing.T) {
	q := messages.QueryFunc(func(context.Context, messages.Request) (tg.MessagesMessagesClass, error) {
		t.Fatal("a bad limit must fail before querying")
		return nil, nil
	})
	for _, n := range []int{-1, 101} {
		var got error
		for _, err := range exportHistory(t.Context(), q, ExportOptions{Type: ExportTypeLast, ScanLimit: n}) {
			got = err
		}
		require.Error(t, got)
	}
}

func TestManualPreviewPageUsesExclusiveMessageID(t *testing.T) {
	calls := 0
	q := messages.QueryFunc(func(_ context.Context, req messages.Request) (tg.MessagesMessagesClass, error) {
		calls++
		require.Equal(t, messages.Request{Limit: 3, OffsetID: 8}, req)
		return &tg.MessagesMessagesSlice{Messages: []tg.MessageClass{
			&tg.Message{ID: 8, Date: 147},
			&tg.Message{ID: 7, Date: 147},
			&tg.Message{ID: 6, Date: 147},
		}}, nil
	})
	opts := ExportOptions{Type: ExportTypeTime, Input: []int{100, 200}, ScanLimit: 3, BeforeID: 8}
	var ids []int
	for m, err := range exportHistory(t.Context(), q, opts) {
		require.NoError(t, err)
		ids = append(ids, m.GetID())
	}
	require.Equal(t, []int{7, 6}, ids)
	require.Equal(t, 1, calls)
}
