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
    // Throughout this chip, define a clock cycle as [rising edge, next rising edge)
    // The first clock cycle after the negative edge of reset will be in S_RESET state,
    // followed by a cycle of S_FRESH state.
    input reset,
    input clock,

    // Access to the current state is allowed during the clock cycle of the fresh state.
    // Full control is handed over to external sources via these pins.
    input [N-1:0] x_select,
    input [N-1:0] y_select,
    input write_enable,
    input to_write,
    output state_output,

    // open is set to 1 at the positive edge of state = fresh.
    // Indicates that current state can be accessed during the current clock cycle.
    // Note that open is set to 1 during (fresh_start, n1_start], not [fresh_start, fresh_end]
    // write_enable must not be 1 at fresh_end or a race condition can cause an unintentional write.
    output open
);
    /*
    A square of cells of conway's game of life.
    */

    /* ------------
        POSITION

        INTERFACE:
            reg ptr_x
            reg ptr_y

            ptr_x and ptr_y specify the current coordinate being processed.
            Only one bit in ptr_x is 1, and only one bit in ptr_y is 1.
            ptr_x[x] = 1 and ptr_y[y] = 1
            (x, y) is the current cell being processed.

            wire ptr_up; 
            wire ptr_down;
            wire ptr_left;
            wire ptr_right;
            Always set to the y/y/x/x value for one cell up/down/left/right  
            relative to the current pointer, wrapping across edges.

            wire ptr_x_next;
            wire ptr_y_next;
            Always set to the coordinates of the next cell to be selected, 
            moving left to right then up to down and wrapping from bottom 
            right to top left.
    ------------ */
    
    reg [N-1:0] ptr_x;
    reg [N-1:0] ptr_y;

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
    This chip walks through every coordinate in the N by N square of cells one by one,
    walking left to right then up to down. At each coordinate (x, y) it visits, it looks at
    the bank containing the current state, extracting:
    - the number of neighbours of the cell at (x, y)
    - the state of the cell at (x, y)
    then decides the next state of the cell at (x, y) and writes it into the bank containing 
    the state being built.
    */

    /* ------------
        MEMORY INTERFACE

        INTERFACE:
            reg swapped;
            toggle swapped to switch the current bank and bank containing state being built.

            reg [7:0] ptr_x_curr;
            reg [7:0] ptr_y_curr;
            wire value_output_curr;
            Wired to the current memory bank
            write_enable = 0 here and to_write is not exposed.

            reg [7:0] ptr_x_build;
            reg [7:0] ptr_y_build;
            reg to_write_build;
            reg write_enable_build;
            Wired to bank containing state being built.
            value_output is not exposed.
        
        EXTERNAL INTERFACE: 
            input x_select
            input y_select
            input write_enable
            input to_write
            output open
            If state == S_FRESH, ptr_x_curr, ptr_y_curr do not control the memory. 
            Instead, the external inputs x_select, y_select, write_enable 
            and to_write control it. Open being 1 always means state == S_FRESH.

    ------------ */

    /*
    If swapped=0, memory_1 is the current state and memory_2 is the state being built.
    if swapped=1, memory_2 is the current state and memory_1 is the state being built.
    */
    reg swapped; 

    /*
    Pointers that specify the memory operation on the bank with
    the current state & wire to support it.
    As we only need to read, write_enable is always false and we do not need to_write.
    */
    reg [N-1:0] ptr_x_curr;
    reg [N-1:0] ptr_y_curr;
    wire value_output_curr;

    /*
    Pointers that specify the memory operation on the bank with
    the state being built.
    As we only need to write, write_enable is always true and we do not need value_output.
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
        reg [11:0] state;
        localparam S_FRESH = 12'b000000000100;
    // END

    assign open = (state == S_FRESH); // --------> TO EXTERNAL INTERFACE

    // Wires which have control over the current bank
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

    // Bank 1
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

    // Bank 2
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
            Running total of neighbours.
    ------------ */
    
    /*
    Imagine a cell X, and its 8 neighbours numbered as such: 
    +----> x
    |1 2 3
    |4 X 5
    |6 7 8
    V
    y

    (This numbering will be used throughout this chip.)

    We want to count the number of neighbours X has,
    and the accumulator stores a running total of current neighbours for the 
    selected cell.
    */

    reg [3:0] neighbours;

    /* ------------
        NEXT CELL STATE COMPUTATION

        wire next_cell_state;
        Consider a cell with state value_output_curr, and
        having a number of neighbours specified in the neighbours register..
        The next state of such a cell is always within next_cell_state.
    ------------ */
    wire next_cell_state;
    NextState state_computer(value_output_curr, neighbours, next_cell_state);

    /* ------------
        STATE REGISTER
        INTERFACE: 
            reg [11:0] state;
            At a rising clock edge, contains old state.
            At falling clock edge, contains current state.
        
            reg loopback_fresh;
            If loopback_fresh is 1, the state after commit will be pre_fresh
            If loopback_fresh is 0, the state after commit will be n1

            reg reset_scheduled;
            If the next clock cycle state will be the reset state.

            wire state_after;
            Contains the state to come after the current stored state, always 
            calculated based on loopback_fresh, reset_scheduled and state.
    ------------ */

    reg loopback_fresh;
    // reg [11:0] state; --> MOVED UP TO MEMORY IMPLEMENTATION SECTION.

    reg reset_scheduled;

    /*
    State diagram:
      reset --> fresh
      pre-fresh -> fresh -> n1 -> n2 -> n3 -> n4 -> n5 -> n6 -> n7 -> n8 -> commit
      commit -> pre-fresh OR n1

    Define a clock cycle as [rising edge, next rising edge)
    Each clock cycle, the chip will be in one state. The state controls what is done 
    in its positive and negative edge. After a clock cycle ends, the next clock cycle 
    will have a different state.
      __      __      __     __    __    __    __    __    __    __    __    __   
    (|  |__)(|  |__)(|  |__)|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__
      reset pre-fresh fresh  n1    n2    n3    n4    n5    n6    n7    n8    commit   

    State indices:
    - reset: 0, pre-fresh: 1, fresh: 2
    - n1: 3, n2: 4, n3: 5, n4: 6, n5: 7, n6: 8, n7: 9, n8: 10
    - commit: 11
    
    If state[i] = 1, the current state is the state at index #i
    */

    localparam S_RESET = 12'b000000000001;
    localparam S_PRE_FRESH = 12'b000000000010;
    // localparam S_FRESH = 12'b000000000100; --> MOVED UP TO MEMORY IMPLEMENTATION SECTION.
    localparam S_N1 = 12'b000000001000;
    localparam S_N2 = 12'b000000010000;
    localparam S_N3 = 12'b000000100000;
    localparam S_N4 = 12'b000001000000;
    localparam S_N5 = 12'b000010000000;
    localparam S_N6 = 12'b000100000000;
    localparam S_N7 = 12'b001000000000;
    localparam S_N8 = 12'b010000000000;
    localparam S_COMMIT = 12'b100000000000;

    wire [11:0] state_after;
    
    assign state_after = reset_scheduled ? S_RESET : (
        state == S_COMMIT ? (
            loopback_fresh ? S_PRE_FRESH : S_N1
        ) : (
            state == S_RESET ? S_FRESH : (state << 1)
        )
    );

    /* ------------
        STATE MACHINE
    ------------ */

    /*
    Every register/interface wire that is in this chip
    is listed below. ^ means a register may only be 
    updated on a positive edge and v means a register may
    only be updated on a negative edge.
    ie. either positive/negative edge triggered flip-flops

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
            // is guaranteed to be one clock cycle of reset 
            // state followed by normal execution.
            reset_scheduled <= 1'b1;
        else begin case (state_after)
            S_RESET: begin
                // -------- POSEDGE FOR RESET
                // The reset state is responsible for
                // initialising registers & memory to
                // a known initial state.
                reset_scheduled <= 1'b0;

                // Initialise swapped
                swapped <= 1'b0;

                // Current bank does not need to be 
                // initialised here as fresh will clear it.
                // It will become building bank in fresh.

                // state already initialised.
                // reset_scheduled already initialised.
            end
            S_PRE_FRESH: begin
                // -------- POSEDGE FOR PRE_FRESH
                // Pre-fresh is responsible for doing the third stage of the write
                // before fresh.
            end
            S_FRESH: begin
                // -------- POSEDGE FOR FRESH
                // The fresh state is reached once a generation is fully 
                // evaluated, before the next generation begins evaluating.
                // It is responsible for setting up the process of evaluating
                // the next generation.
                // It also gives external chips a window to alter the current 
                // state.

                // Requires: Currently selected cell is (0, 0), ie. the start
                // So that the entire grid can be processed from start to finish.
                // Ensured by commit and reset.

                // Swap the building bank to become the current bank and
                // the current bank to be the building bank.
                swapped <= ~swapped;

                // After reset, the wires to current bank specify clearing
                // on a blank bank.
                // After commit, the wires specify reading of the cell at the
                // previously selected coordinate. 
                // No changes to these wires are needed.
            end
            S_N1, S_N2, S_N3, S_N4,
            S_N5, S_N6, S_N7, S_N8: begin
                // -------- POSEDGE FOR N#
                // Stage nX adds the state of neighbour X to the neighbour counter.
                // n1 requires neighbours = 0. This is ensured by commit and reset.

                case (state_after)
                    S_N1: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_up; end
                    S_N2: begin ptr_x_curr <= ptr_x; ptr_y_curr <= ptr_up; end
                    S_N3: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_up; end
                    S_N4: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_y; end
                    S_N5: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_y; end
                    S_N6: begin ptr_x_curr <= ptr_left; ptr_y_curr <= ptr_down; end
                    S_N7: begin ptr_x_curr <= ptr_x; ptr_y_curr <= ptr_down; end
                    S_N8: begin ptr_x_curr <= ptr_right; ptr_y_curr <= ptr_down; end
                endcase
            end
            S_COMMIT: begin
                // -------- POSEDGE FOR COMMIT
                // Commit fetches the state of the currently selected cell. It commits
                // its next state (computed based on the number of neighbours it has and 
                // its current state) to the to_write register.
                // It also then increments the currently selected cell, and arranges for
                // a subsequent fresh if the new selection is (0, 0) (indicating that the
                // current generation has finished computation).
                // It also resets the neighbour counter for the next cell.

                // As enable, x_ptr, y_ptr and to_write cannot truly be switched 
                // simultaneously. A write to the latch array must occur in the following 
                // three stages
                // to prevent race conditions.
                // 1. enable = 0 (n8)
                // 2. x_ptr, y_ptr = (x, y) to_write = D (commit)
                // 3. enable = 1 (pre-fresh / n1)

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

                // Reset building bank
                // It will be used as the current bank in 
                // the fresh state.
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
                // Pre-fresh is responsible for completing write
                // stage #3 to store the last cell processed in the
                // grid, ie. the bottom right cell.
                // Before fresh takes over.
                // WRITE STAGE #3
                write_enable_build <= 1;
            end
            S_FRESH: begin
                // -------- NEGEDGE FOR FRESH
                // Clear the building bank.
                ptr_x_build <= {N{1'b1}};
                ptr_y_build <= {N{1'b1}};
                to_write_build <= 0;
            end
            S_N1, S_N2, S_N3, S_N4,
            S_N5, S_N6, S_N7, S_N8: begin
                // -------- NEGEDGE FOR N#
                neighbours <= neighbours + value_output_curr;

                if (state == S_N8)
                    write_enable_build <= 0; // WRITE STAGE #1
                else if (state == S_N1)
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

                // Arrange fresh if needed
                if (ptr_x_next == {{(N-1){1'b0}}, 1'b1} &&
                    ptr_y_next == {{(N-1){1'b0}}, 1'b1}) 
                    loopback_fresh <= 1;
                else
                    loopback_fresh <= 0;

                // Reset neighbour counter for next cell.
                neighbours <= 4'b0000;
            end
        endcase
    end
endmodule
