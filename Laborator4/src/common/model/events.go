package model

// Events published on the message broker of Laboratory 1
// (contracts/employee-events.md).
const (
	// EventsTopic is the topic of the employee events.
	EventsTopic = "employees"
	// EmployeeUpsertedType is the envelope type of EmployeeUpserted.
	EmployeeUpsertedType = "EmployeeUpserted"
)

// EmployeeUpserted: the full state of one employee of a source node, at a
// given revision of that source (1, 2, 3... per employee). Applying it is an
// idempotent PUT with X-Source-Revision: a redelivered or late message never
// overwrites a newer state.
type EmployeeUpserted struct {
	Source   string   `json:"source"`   // From of the source node, e.g. source-broker@host
	Revision int64    `json:"revision"` // revision of this employee at the source
	Employee Employee `json:"employee"` // id, name, department, position, email, salary
}
