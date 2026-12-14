package host

import "fmt"

func fmtErr(f string, a ...any) error { return fmt.Errorf(f, a...) }
