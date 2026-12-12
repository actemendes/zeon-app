//go:build !android || !zeon_route_validation

package hcore

import (
	"context"

	"github.com/hiddify/hiddify-core/v2/hcommon"
)

func androidValidationProbe(context.Context, string) *hcommon.Response { return nil }
