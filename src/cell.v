// Conway's game of life implementation

module NextState(
    input state,
    input  [3:0] count,
    output next
);
    /*
    Given the number of neighbours a cell has and it's state,
    output the cell's state in the subsequent generation.
    */
    assign next = (
        (count == 2'd3)
        || ((state) && (count == 2'd2))
    );
endmodule

module SquareMemory #(
    parameter N = 8
)(
    input [N-1:0] x_select,
    input [N-1:0] y_select,
    input write_enable,
    input to_write,
    output value_output
);
    /*
    A square matrix of D latches.
    A cell (x, y) is always selected if x_select[x] and y_select[y] are both 1.
    value_output is always the or-sum of the values of all selected latches.
    if write_enable is high, the value stored in the selected latch is always to_write.
    */

    reg memory [N-1:0][N-1:0]; // memory[x][y] is the register for address (x, y)
    wire [N*N - 1:0] result; // result[x + y*N] = value of (x, y) if it is selected else 0

    genvar x;
    genvar y;
    generate 
        for (y = 0; y < N; y = y+1) begin : gen_y
            for (x = 0; x < N; x = x+1) begin : gen_x
                wire cell_selected;
                assign cell_selected = x_select[x] && y_select[y];
                
                /* verilator lint_off LATCH */
                always @(*) begin
                    if (write_enable && cell_selected) 
                        memory[x][y] = (to_write);
                end
                /* verilator lint_on LATCH */

                assign result[x + y*N] = (memory[x][y] && cell_selected);
            end
        end
    endgenerate

    assign value_output = |result;
endmodule


module Square #(
    parameter N = 8
)(
    // Throughout this chip, 
    // define a clock cycle as [rising edge, next rising edge)
    // S_[...] refers to a state of the finite state machine
    // aliveness of a cell refers to the dead/alive state of a cell
    // grid refers to a conway's game of life grid.

    // After reset is asserted, the first clock cycle where reset is not asserted at
    // the rising edge will be in S_RESET. This cycle will be followed by a cycle of S_FRESH.
    input reset,
    input clock,

    // Access to the current grid is allowed from after the rising edge of S_FRESH
    // to the rising edge of the subsequent S_NEIGHBOUR.
    // Full control of its bank is handed over to external sources via these pins.
    input [N-1:0] x_select,
    input [N-1:0] y_select,
    input write_enable,
    input to_write,
    output state_output,

    // open is set to 1 by the rising edge of S_FRESH and set to 0 by the rising edge
    // of the subsequent S_NEIGHBOUR. When 1, current grid can be accessed.
    // Note that write_enable must not be 1 at the last instant (the rising edge of 
    // the S_NEIGHBOUR) or a race condition can cause unintentional write(s).
    output open,
    // if pause is 1 at the rising edge of the clock cycle right after S_FRESH,
    // that clock cycle will also be S_FRESH -- the open period is extended.
    input pause

    , output reg [2:0] state_after // TODO: ADDED FOR DEBUG
    , output reg [N-1:0] ptr_x // TODO: ADDED FOR DEBUG
    , output reg [N-1:0] ptr_y // TODO: ADDED FOR DEBUG
    , output reg [2:0] neighbour // TODO: ADDED for debug
);
    /*
    This chip runs a grid of cells of conway's game of life.
    */

    /* ------------
        POSITION

        INTERFACE:
            reg ptr_x
            reg ptr_y

            ptr_x and ptr_y specify the coordinate of the active cell,
            the cell currently having its aliveness at the next generation be
            computed and stored.

            Only one bit in ptr_x is 1, and only one bit in ptr_y is 1.
            Where ptr_x[x] = 1 and ptr_y[y] = 1,
            (x, y) is the coordinate stored.

            wire ptr_up; 
            wire ptr_down;
            wire ptr_left;
            wire ptr_right;
            Always set to the y/y/x/x value for one cell up/down/left/right  
            relative to the pointer, wrapping across edges.

            wire ptr_x_next;
            wire ptr_y_next;
            Always set to the coordinates of the next active cell
            moving left to right then up to down (aka. row-major order)
            and wrapping from bottom right to top left.
    ------------ */
    
    // reg [N-1:0] ptr_x; // TODO: COMMENTED FOR DEBUG
    // reg [N-1:0] ptr_y; // TODO: COMMENTED FOR DEBUG

    // {lowest, ..., highest} and {right, ..., left}
    wire [N-1:0] ptr_up; 
    assign ptr_up = {ptr_y[0], ptr_y[N-1:1]};
    wire [N-1:0] ptr_down;
    assign ptr_down = {ptr_y[N-2:0], ptr_y[N-1]};
    wire [N-1:0] ptr_left;
    assign ptr_left = {ptr_x[0], ptr_x[N-1:1]};
    wire [N-1:0] ptr_right;
    assign ptr_right = {ptr_x[N-2:0], ptr_x[N-1]};

    wire [N-1:0] ptr_x_next;
    assign ptr_x_next = ptr_right;
    wire [N-1:0] ptr_y_next;
    assign ptr_y_next = (ptr_x == {1'b1, {(N-1){1'b0}}} ) ? ptr_down : ptr_y;

    /*
    There are two memory banks. At any point in time, one stores the grid for the current generation
    (current_bank), and the other (build_bank) stores the grid for the next generation, which we aim
    to compute.

    To compute the next generation, this chip walks through every coordinate in the N by N 
    grid of cells one by one, beginning from the top left then walking left to right then top 
    to bottom (row-major order) till the last cell at the bottom right.
    
    At each coordinate, it computes and stores the aliveness of the cell at that coordinate in the 
    next generation.

    To do so,
    1. It looks at current_bank, extracting
    - the current number of neighbours of the cell
    - the current aliveness of the cell 
    2. It then computes the aliveness of that cell in the next generation, and stores it in
       build_bank.

    At any point in time, the cell which is currently having its aliveness in the next generation be 
    computed is referred to as the active cell.
    */

    /* ------------
        MEMORY INTERFACE

        INTERFACE:
            reg swapped;
            Toggle its value to switch current_bank and build_bank.

            reg [7:0] ptr_x_curr;
            reg [7:0] ptr_y_curr;
            wire value_output_curr;
            Wired to current_bank
            write_enable = 0 here and to_write is not exposed.

            reg [7:0] ptr_x_build;
            reg [7:0] ptr_y_build;
            reg to_write_build;
            reg write_enable_build;
            Wired to build_bank
            value_output is not exposed.
        
        EXTERNAL INTERFACE: 
            input x_select
            input y_select
            input write_enable
            input to_write
            output open
            After the rising edge of S_FRESH till the rising edge of the subsequent S_NEIGHBOUR,
            ptr_x_curr, ptr_y_curr do not control the memory. 
            Instead, the external inputs x_select, y_select, write_enable and to_write 
            control it. 
            Open is 1 after the rising edge of S_FRESH till the rising edge of the subsequent 
            S_NEIGHBOUR

    ------------ */

    /*
    If swapped=0, memory_1 is the current_bank and memory_2 is build_bank.
    if swapped=1, memory_2 is the current_bank and memory_1 is build_bank.
    */
    reg swapped; 

    /*
    Pointers that specify the memory operation on current_bank & the wire to 
    get read result
    As we only need to read, write_enable is always false and we do not need to_write.
    */
    reg [N-1:0] ptr_x_curr;
    reg [N-1:0] ptr_y_curr;
    wire value_output_curr;

    /*
    Pointers that specify the memory operation on the build_bank.
    As we only need to write, we do not need value_output.
    */
    reg [N-1:0] ptr_x_build;
    reg [N-1:0] ptr_y_build;
    reg to_write_build;
    reg write_enable_build;

    /* ------------
        MEMORY IMPLEMENTATION
    ------------ */

    // THESE DEFINITIONS BELONG IN THE STATE REGISTER SECTION
    // BUT MUST BE MOVED UP TO BE USED HERE
        reg [3:0] state;
        localparam S_FRESH = 3'd2;
    // END

    assign open = (state == S_FRESH); // --------> TO EXTERNAL INTERFACE

    // Wires which have control over the current_bank
    wire [N-1:0] mem_x_curr;
    wire [N-1:0] mem_y_curr;
    wire mem_enable_curr;
    wire mem_to_write_curr;
    assign {
        mem_x_curr, mem_y_curr, mem_enable_curr, mem_to_write_curr 
    } = open ? {
        x_select, y_select, write_enable, to_write // --------> FROM EXTERNAL INTERFACE
    } : {
        ptr_x_curr, ptr_y_curr, 1'b0, 1'b0
    };

    // memory_1
    wire [N-1:0] x_select_1;
    wire [N-1:0] y_select_1; 
    wire write_enable_1;
    wire to_write_1;
    wire value_output_1;
    SquareMemory #(.N(N)) memory_1(x_select_1, y_select_1, write_enable_1, to_write_1, value_output_1);
    assign {
        x_select_1, y_select_1, write_enable_1, to_write_1
    } = !swapped ? {
        mem_x_curr, mem_y_curr, mem_enable_curr, mem_to_write_curr 
    } : {
        ptr_x_build, ptr_y_build, write_enable_build, to_write_build
    };

    // memory_2
    wire [N-1:0] x_select_2;
    wire [N-1:0] y_select_2; 
    wire write_enable_2;
    wire to_write_2;
    wire value_output_2;
    SquareMemory #(.N(N)) memory_2(x_select_2, y_select_2, write_enable_2, to_write_2, value_output_2);
    assign {
        x_select_2, y_select_2, write_enable_2, to_write_2
    } = swapped ? {
        mem_x_curr, mem_y_curr, mem_enable_curr, mem_to_write_curr 
    } : {
        ptr_x_build, ptr_y_build, write_enable_build, to_write_build
    };

    assign value_output_curr = !swapped ? value_output_1 : value_output_2;
    assign state_output = (value_output_curr && open); // --------> TO EXTERNAL INTERFACE

    /* ------------
        NEIGHBOUR COUNTER
        INTERFACE:
            reg [3:0] neighbours;
            Running total of live neighbours which the active cell has in
            the current generation.
            reg [7:0] neighbour;
            Which neighbour we are currently visiting.
    ------------ */
    
    /*
    For a cell X, its 8 neighbours are numbered as such: 
    +----> x
    |1 2 3
    |4 X 5
    |6 7 8
    V
    y

    This numbering and comvention of positive-x pointing towards the right and positive y
    pointing downwards will be used throughout this chip.

    We want to count the number of neighbours the active cell has in the current
    generation. This is done with reg [3:0] neighbours storing a running total of neighbours,
    and neighbour+1 storing which neighbour we are at.
    */

    // reg [2:0] neighbour; // TODO: Commented for debug
    reg [3:0] neighbours;

    /* ------------
        NEXT CELL STATE COMPUTATION

        wire next_cell_state;
        Consider a cell with state wire value_output_curr, and
        having a number of neighbours specified in the reg [3:0] neighbours.
        The next state of such a cell is always within next_cell_state.
    ------------ */
    wire next_cell_state;
    NextState state_computer(value_output_curr, neighbours, next_cell_state);

    /* ------------
        STATE REGISTER
        INTERFACE: 
            reg [11:0] state;
            At falling clock edge, contains current state.
            At a rising clock edge, contains state of the previous cycle. (YES YOU READ 
            THAT RIGHT TAKE NOTE.)
        
            reg loopback_fresh;
            If loopback_fresh is 1, the state after S_COMMIT will be S_PRE_FRESH
            If loopback_fresh is 0, the state after S_COMMIT will be S_NEIGHBOUR

            reg reset_scheduled;
            At the rising edge of reset, it will be set to 1.
            If reset is high at the rising edge of clock, it will be set to 1.
            If it is 1, the state of the next clock cycle without reset high at the rising 
            edge will be S_RESET.

            wire state_after;
            Contains the state to come after the state in reg[11:0] state, always 
            calculated based on loopback_fresh, reset_scheduled and state.
            Therefore, contains current state at rising clock edge.
    ------------ */

    reg loopback_fresh;
    // reg [2:0] state; --> MOVED UP TO MEMORY IMPLEMENTATION SECTION.

    reg reset_scheduled;

    /*
    State diagram:
                     +--+
                     |  | if pause = 1
                     |  v
        S_RESET --> S_FRESH --> S_NEIGHBOUR --> S_COMMIT --> S_PRE_FRESH
                    ^             |    ^                          |
                    |             |    | x7                       |
                    |             +----+                          |
                    +---------------------------------------------+

    Define a clock cycle as [rising edge, next rising edge)
    Each clock cycle, the chip will be in one state. The state controls what is done 
    in its positive and negative edge. After a clock cycle ends, the next clock cycle 
    will have a different state.

    State indices:
    - S_RESET: 0, S_PRE_FRESH: 1, S_FRESH: 2
    - S_NEIGHBOUR: 3
    - S_COMMIT: 4
    */

    localparam S_RESET = 3'd0;
    localparam S_PRE_FRESH = 3'd1;
    // localparam S_FRESH = 3'd2; --> MOVED UP TO MEMORY IMPLEMENTATION SECTION.
    localparam S_NEIGHBOUR = 3'd3;
    localparam S_COMMIT = 3'd4;

    // wire [2:0] state_after; // TODO: COMMENTED FOR DEBUG
    
    always @(*) begin
        state_after = S_RESET; // Should never happen.

        if (reset_scheduled)
            state_after = S_RESET;
        else if (state == S_COMMIT) begin
            if (loopback_fresh)
                state_after = S_PRE_FRESH;
            else 
                state_after = S_NEIGHBOUR;
        end
        else if (state == S_PRE_FRESH)
            state_after = S_FRESH;
        else if (state == S_RESET)
            state_after = S_FRESH;
        else if (state == S_NEIGHBOUR) begin
            if (neighbour == 0)
                state_after = S_COMMIT;
            else 
                state_after = S_NEIGHBOUR;
        end
        else if (state == S_FRESH) begin
            if (pause) 
                state_after = S_FRESH;
            else 
                state_after = S_NEIGHBOUR;
        end
    end

    /* ------------
        STATE MACHINE
    ------------ */

    /*
    Every register/interface wire that is in this chip
    is listed below. ^ means a register may only be 
    updated on a positive edge and v means a register may
    only be updated on a negative edge.
    Due to hardware limitation where a flip-flop can only be
    positive or negative edge triggered.

    Position:
        reg ptr_x               v
        reg ptr_y               v
        wire ptr_up; 
        wire ptr_down;
        wire ptr_left;
        wire ptr_right;

    Memory:
        reg swapped;            ^

        reg [7:0] ptr_x_curr;   ^
        reg [7:0] ptr_y_curr;   ^
        wire value_output_curr;

        reg [7:0] ptr_x_build;  v
        reg [7:0] ptr_y_build;  v
        reg to_write_build;     v
        reg write_enable_build; v

        current and building banks
    
    Neighbour counter:
        reg [3:0] neighbours;   v
        reg [3:0] neighbour;   v
    
    State:
        reg [10:0] state;       ^
        reg reset_scheduled;    ^
        reg loopback_fresh;     v

    Next cell state computation:
        wire next_cell_state
    */

    always @(posedge clock or posedge reset) begin
        if (reset) 
            // We want to make it such that no matter what,
            // if there is a positive edge of reset, there 
            // is guaranteed to be one clock cycle of S_RESET 
            // followed by normal execution.
            reset_scheduled <= 1'b1;
        else begin case (state_after)
            S_RESET: begin
                /* -------- POSEDGE FOR RESET
                S_RESET is responsible for:
                1(^v): Initialising uninitialised registers & memory that we need
                        to be in a known initial state to a known initial state.
                2(^ ): Clearing the reset scheduled
                */
                reset_scheduled <= 1'b0;

                // Initialise swapped
                swapped <= 1'b0;

                // Current bank does not need to be 
                // initialised here as fresh will clear it.
                // It will become building bank in fresh.

                // reg [11:0] state initialised at bottom of this always block.
            end
            S_PRE_FRESH: begin
                /* -------- POSEDGE FOR PRE_FRESH
                S_PRE_FRESH is responsible for:
                1( v). Completing the third stage of the write for the last cell (bottom right), 
                        which S_FRESH cannot do. (see: S_COMMIT documentation)
                */
            end
            S_FRESH: begin
                /* -------- POSEDGE FOR FRESH
                S_FRESH is reached once a generation is fully 
                evaluated, before the next generation begins evaluating.
                It also gives external chips a window to alter the current 
                state.

                It is responsible for:
                1(^ ). Swapping build_bank and current_bank,
                2( v). Clearing build_bank.
                3(  ). Setting open to 1
                */

                // Requires: Active cell is (0, 0), ie. the start
                // So that the entire grid can be processed from start to finish.
                // Ensured by commit and reset.

                // Swap the building bank to become the current bank and
                // the current bank to be the building bank.
                // As S_FRESH can be extended indefinitely, the flip should only
                // occur on the first S_FRESH clock cycle, ie. the previous state 
                // was not S_FRESH
                if (state != S_FRESH)
                    swapped <= ~swapped;
            end
            S_NEIGHBOUR: begin
                /* -------- POSEDGE FOR N#
                The first S_NEIGHBOUR requires neighbours = 0. This is ensured by S_COMMIT 
                and S_RESET.
                The first S_NEIGHBOUR requires neighbour = 0. This is ensured by S_RESET and the
                last S_NEIGHBOUR.
                NX are responsible for:
                1(^ ). Obtaining the aliveness of neighbour #X of active cell in the current 
                        generation
                2( v). Adding that aliveness (1 or 0) to the neighbours running counter
                
                The first S_NEIGHBOUR is also responsible for:
                1( v). Write stage #3 (see: S_COMMIT documentation)
                
                The last S_NEIGHBOUR is also responsible for:
                1( v). Write stage #1 (see: S_COMMIT documentation)
                */

                case (neighbour)
                    1-1: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_up; end
                    2-1: begin ptr_x_curr <= ptr_x; ptr_y_curr <= ptr_up; end
                    3-1: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_up; end
                    4-1: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_y; end
                    5-1: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_y; end
                    6-1: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_down; end
                    7-1: begin ptr_x_curr <= ptr_x; ptr_y_curr <= ptr_down; end
                    8-1: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_down; end
                endcase
            end
            S_COMMIT: begin
                /* -------- POSEDGE FOR COMMIT
                S_COMMIT is responsible for:
                1(^ ). Fetching the current aliveness of the active cell. 
                2( v). Committing aliveness of active cell in next generation to to_write_build
                3( v). Moving the active cell forward.
                4( v). Arranging for subsequent S_FRESH if generation is complete
                5( v). Resetting neighbour running counter
                */

                // As enable, x_ptr, y_ptr and to_write cannot truly be switched 
                // simultaneously, a write to the latch array must occur in the following 
                // three stages to prevent race conditions.
                // 1. enable = 0 (last S_NEIGHBOUR)
                // 2. x_ptr, y_ptr = (x, y) to_write = D (S_COMMIT)
                // 3. enable = 1 (S_PRE_FRESH or first S_NEIGHBOUR)

                ptr_x_curr <= ptr_x; 
                ptr_y_curr <= ptr_y;
            end
        endcase state <= state_after; end
    end
    
    always @(negedge clock) begin
        case (state)
            S_RESET: begin
                // -------- NEGEDGE FOR RESET
                // Initialise neighbours
                neighbours <= 4'b0000;
                neighbour <= 0;

                // Reset build_bank
                // It will be used as the current_bank in 
                // S_FRESH.
                ptr_x_build <= {N{1'b1}};
                ptr_y_build <= {N{1'b1}};
                to_write_build <= 1'b0;
                write_enable_build <= 1'b1;

                // Initialise pointer to (0, 0)
                ptr_x <= {{(N-1){1'b0}}, 1'b1};
                ptr_y <= {{(N-1){1'b0}}, 1'b1};

                // Initialise known default.
                loopback_fresh <= 1'b0;
            end
            S_PRE_FRESH: begin
                // -------- NEGEDGE FOR PRE-FRESH
                // WRITE STAGE #3
                write_enable_build <= 1;
            end
            S_FRESH: begin
                // -------- NEGEDGE FOR FRESH
                // Clear the building bank.
                ptr_x_build <= {N{1'b1}};
                ptr_y_build <= {N{1'b1}};
                to_write_build <= 0;
                write_enable_build <= 1;
            end
            S_NEIGHBOUR: begin
                // -------- NEGEDGE FOR N#
                neighbours <= neighbours + value_output_curr;
                neighbour <= neighbour + 1; // Loops back to 0 when it is 7.

                if (neighbour == 8-1)
                    write_enable_build <= 0; // WRITE STAGE #1
                else if (neighbour == 1-1)
                    write_enable_build <= 1; // WRITE STAGE #3
            end
            S_COMMIT: begin
                // -------- NEGEDGE FOR COMMIT
                // Commit new state to to_write_build
                // WRITE STAGE #2
                to_write_build <= next_cell_state;
                ptr_x_build <= ptr_x;
                ptr_y_build <= ptr_y;

                // Increment cell
                ptr_x <= ptr_x_next;
                ptr_y <= ptr_y_next;

                // Arrange for S_FRESH if needed
                if (ptr_x_next == {{(N-1){1'b0}}, 1'b1} &&
                    ptr_y_next == {{(N-1){1'b0}}, 1'b1}) 
                    loopback_fresh <= 1;
                else
                    loopback_fresh <= 0;

                // Reset neighbour counters for next cell.
                neighbours <= 4'b0000;
            end
        endcase
    end
endmodule
